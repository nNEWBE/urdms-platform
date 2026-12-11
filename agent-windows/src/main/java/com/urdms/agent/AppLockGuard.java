package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.sun.jna.platform.win32.Advapi32Util;
import com.sun.jna.platform.win32.Kernel32;
import com.sun.jna.platform.win32.WinNT;
import com.sun.jna.platform.win32.WinReg;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * SYSTEM-enforced per-app uninstall lock for lab PCs.
 *
 * Works alongside {@link ProtectedApps} (user-session dialog/fallback) and {@link WatchdogService} (SYSTEM):
 * 1. Persists protectedApps + original registry/ACL backups inside %ProgramData%\URDMS\vault\ (SYSTEM/Admin write-only).
 * 2. Redirects each locked app's UninstallString (HKLM, HKLM32, or loaded HKU\<SID>) to
 *    `javaw.exe -jar urdms-agent.jar --uninstall-protected <appKey>` so clicking Uninstall in Windows Settings
 *    or Control Panel pops up the URDMS admin password prompt first.
 * 3. Protects HKU\<SID>\...\Uninstall\<subkey> registry ACLs and non-OS dedicated InstallLocation folders
 *    (Users: deny Delete/DeleteChild; read/execute remains intact so students use apps normally).
 * 4. Monitors processes with SYSTEM/SeDebugPrivilege to kill unauthorized elevated msiexec / winget / unins*.exe
 *    attempts targeting a locked app unless temporarily unlocked by password or remote console authorization.
 */
public final class AppLockGuard {
    private static final ObjectMapper JSON = new ObjectMapper();
    private static final String UNINSTALL_SUBPATH = "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall";
    private static final Pattern GUID_PAT = Pattern.compile("\\{[0-9A-Fa-f-]{36}\\}");
    private static final long ALLOW_MS = 10 * 60_000L;

    private AppLockGuard() {}

    public record ProtectedSpec(String key, String name) {}

    public static final class SavedLockState {
        public String key;
        public String name;
        public String regHive; // HKLM | HKLM32 | HKU
        public String regPath; // e.g. SOFTWARE\...\Uninstall\Subkey or <SID>\SOFTWARE\...\Uninstall\Subkey
        public int regWow;
        public String origUninstall;
        public String origQuietUninstall;
        public String installDir;
        public boolean folderLocked;
        public String uninstallerExe;
        public String productCode;
    }

    private record RegApp(String matchKey, String actualKey, String regHive, String regPath, int regWow,
                          String name, String installLocation, String uninstallString, String quietUninstallString) {}

    private static final Map<String, Long> localAllowedUntil = new ConcurrentHashMap<>();

    public static Path protectedAppsFile() { return TamperGuard.vaultDir().resolve("protected-apps.json"); }

    public static Path stateFile() { return TamperGuard.vaultDir().resolve("protected-apps-state.json"); }

    public static Path elevatedAllowFile() { return TamperGuard.vaultDir().resolve("elevated-allow.dat"); }

    public static Path alertFile() { return TamperGuard.vaultDir().resolve("app-lock-alert.txt"); }

    public static synchronized boolean hasLockedApps() {
        return !loadSpecs().isEmpty() || !loadStates().isEmpty();
    }

    public static synchronized List<ProtectedSpec> loadSpecs() {
        Path f = protectedAppsFile();
        if (!Files.isRegularFile(f)) return List.of();
        try {
            JsonNode arr = JSON.readTree(Files.readString(f, StandardCharsets.UTF_8));
            if (!arr.isArray()) return List.of();
            List<ProtectedSpec> out = new ArrayList<>();
            for (JsonNode n : arr) {
                String k = n.path("key").asText("").trim();
                String nm = n.path("name").asText("").trim();
                if (!nm.isEmpty() && !nm.toLowerCase(Locale.ROOT).contains("urdms")) out.add(new ProtectedSpec(k, nm));
            }
            return out;
        } catch (Exception e) {
            return List.of();
        }
    }

    public static synchronized Map<String, SavedLockState> loadStates() {
        Path f = stateFile();
        Map<String, SavedLockState> out = new LinkedHashMap<>();
        if (!Files.isRegularFile(f)) return out;
        try {
            JsonNode root = JSON.readTree(Files.readString(f, StandardCharsets.UTF_8));
            if (root != null && root.isObject()) {
                var it = root.fields();
                while (it.hasNext()) {
                    var e = it.next();
                    out.put(e.getKey(), JSON.treeToValue(e.getValue(), SavedLockState.class));
                }
            }
        } catch (Exception e) {
            Log.warn("AppLockGuard: could not read state: " + e.getMessage());
        }
        return out;
    }

    private static synchronized void saveStates(Map<String, SavedLockState> states) {
        try {
            Files.createDirectories(TamperGuard.vaultDir());
            Path tmp = stateFile().resolveSibling("protected-apps-state.json.tmp");
            Files.writeString(tmp, JSON.writerWithDefaultPrettyPrinter().writeValueAsString(states), StandardCharsets.UTF_8);
            Files.move(tmp, stateFile(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            TamperGuard.lockVaultAcl();
        } catch (Exception e) {
            Log.warn("AppLockGuard: could not save state: " + e.getMessage());
        }
    }

    /** Called by WatchdogService (SYSTEM) when syncing tamper-config from Core Server. */
    public static synchronized void syncFromServer(JsonNode protectedAppsNode) {
        if (protectedAppsNode == null || !protectedAppsNode.isArray()) return;
        try {
            Files.createDirectories(TamperGuard.vaultDir());
            Path tmp = protectedAppsFile().resolveSibling("protected-apps.json.tmp");
            Files.writeString(tmp, JSON.writeValueAsString(protectedAppsNode), StandardCharsets.UTF_8);
            Files.move(tmp, protectedAppsFile(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            TamperGuard.lockVaultAcl();
        } catch (Exception e) {
            Log.warn("AppLockGuard: could not persist protected-apps.json: " + e.getMessage());
        }
        reconcileLocks();
    }

    /** Checks whether a registry key or app name is protected in vault/state. */
    public static synchronized boolean isKeyOrNameProtected(String appKey, String appName) {
        String kl = appKey == null ? "" : appKey.trim().toLowerCase(Locale.ROOT);
        String nl = appName == null ? "" : appName.trim().toLowerCase(Locale.ROOT);
        for (ProtectedSpec s : loadSpecs()) {
            if (!kl.isEmpty() && !s.key().isEmpty() && kl.equals(s.key().toLowerCase(Locale.ROOT))) return true;
            if (!nl.isEmpty() && nl.equals(s.name().toLowerCase(Locale.ROOT))) return true;
        }
        for (SavedLockState st : loadStates().values()) {
            if (!kl.isEmpty() && kl.equalsIgnoreCase(st.key)) return true;
            if (!nl.isEmpty() && nl.equalsIgnoreCase(st.name)) return true;
        }
        return false;
    }

    /** Reconciles Windows registry uninstall wrappers + safe folder ACLs against protected-apps.json (runs as SYSTEM). */
    public static synchronized void reconcileLocks() {
        if (!Autostart.isAdmin() && !Elevation.isElevated()) return;
        List<ProtectedSpec> specs = loadSpecs();
        Map<String, SavedLockState> states = loadStates();
        Path jar = AgentUpdater.selfJar();

        // 1. Unlock any app removed from protected-apps.json (unless actively mid-uninstall? Removing means admin unlocked it).
        List<String> toRemove = new ArrayList<>();
        for (Map.Entry<String, SavedLockState> e : states.entrySet()) {
            SavedLockState st = e.getValue();
            boolean stillWanted = specs.stream().anyMatch(s ->
                    (!s.key().isEmpty() && s.key().equalsIgnoreCase(st.key))
                    || s.name().equalsIgnoreCase(st.name));
            if (!stillWanted) {
                restoreEntry(st);
                toRemove.add(e.getKey());
            }
        }
        if (!toRemove.isEmpty()) {
            for (String k : toRemove) states.remove(k);
            saveStates(states);
        }

        if (specs.isEmpty() || jar == null) return;

        // 2. Apply locks for each requested app unless temporarily unlocked for an active authorized uninstall.
        List<RegApp> scanned = scanAllHives();
        boolean changed = false;
        for (ProtectedSpec spec : specs) {
            for (RegApp ra : scanned) {
                if (!matchesSpec(spec, ra)) continue;
                if (ra.name.toLowerCase(Locale.ROOT).contains("urdms")) continue;
                if (isTemporarilyAllowed(ra.actualKey, ra.name, null)) continue;

                SavedLockState st = states.get(ra.actualKey);
                if (st == null) {
                    st = new SavedLockState();
                    st.key = ra.actualKey;
                    st.name = ra.name;
                    st.regHive = ra.regHive;
                    st.regPath = ra.regPath;
                    st.regWow = ra.regWow;
                    st.productCode = guid(ra.uninstallString);
                    if (st.productCode == null) st.productCode = guid(ra.actualKey);
                }

                // Only record originals when not already wrapped by us.
                if (ra.uninstallString != null && !ra.uninstallString.isBlank()
                        && !ra.uninstallString.contains("--uninstall-protected")) {
                    st.origUninstall = ra.uninstallString;
                    st.origQuietUninstall = ra.quietUninstallString;
                    st.uninstallerExe = extractSafeUninstallerExe(ra.uninstallString);
                    changed = true;
                }
                if (st.origUninstall == null || st.origUninstall.isBlank()) continue;

                String safeDir = safeAppDir(ra.installLocation);
                if (safeDir != null && !safeDir.equals(st.installDir)) {
                    st.installDir = safeDir;
                    changed = true;
                }

                // Wrap registry UninstallString -> --uninstall-protected
                String wrapperCmd = buildWrapperCmd(jar, st.key);
                if (ra.uninstallString == null || !ra.uninstallString.contains("--uninstall-protected")) {
                    try {
                        WinReg.HKEY root = hiveRoot(st.regHive);
                        Advapi32Util.registrySetStringValue(root, st.regPath, "UninstallString", wrapperCmd, st.regWow);
                        if (ra.quietUninstallString != null && !ra.quietUninstallString.isBlank()) {
                            Advapi32Util.registryDeleteValue(root, st.regPath, "QuietUninstallString", st.regWow);
                        }
                        if ("HKU".equals(st.regHive)) lockUserRegistryKey(st.regPath);
                        changed = true;
                    } catch (Exception e) {
                        Log.warn("AppLockGuard: could not wrap registry for " + st.name + ": " + e.getMessage());
                    }
                }

                // Restrict folder deletion by Users while preserving read/execute
                if (st.installDir != null && !st.folderLocked) {
                    if (lockAppFolderAcl(Path.of(st.installDir), st.uninstallerExe)) {
                        st.folderLocked = true;
                        changed = true;
                    }
                }
                states.put(st.key, st);
            }
        }
        if (changed) saveStates(states);
    }

    /** Restores EVERY locked app back to its original Windows uninstall entry and ACLs (used when uninstalling URDMS). */
    public static synchronized void restoreAllForUninstall() {
        Map<String, SavedLockState> states = loadStates();
        for (SavedLockState st : states.values()) {
            restoreEntry(st);
        }
        states.clear();
        saveStates(states);
        try { Files.deleteIfExists(protectedAppsFile()); } catch (IOException ignored) { }
        try { Files.deleteIfExists(stateFile()); } catch (IOException ignored) { }
        try { Files.deleteIfExists(elevatedAllowFile()); } catch (IOException ignored) { }
        try { Files.deleteIfExists(alertFile()); } catch (IOException ignored) { }
    }

    /** Called by WatchdogService (SYSTEM) after password verification in --uninstall-protected. */
    public static synchronized String prepareAuthorizedUninstall(String requestedKey) {
        Map<String, SavedLockState> states = loadStates();
        SavedLockState st = findState(states, requestedKey);
        if (st == null) return null;
        allowLocal(st.key, st.name);
        restoreEntry(st);
        return st.origUninstall;
    }

    /** Called by ElevatedActions (SYSTEM) right before SoftwareOps.uninstall(appKey). */
    public static synchronized void beforeAuthorizedUninstall(String appKey) {
        if (appKey == null || appKey.isBlank()) return;
        writeElevatedAllow(appKey);
        Map<String, SavedLockState> states = loadStates();
        InstalledApps.App app = InstalledApps.byKey(appKey).orElse(null);
        SavedLockState st = findState(states, appKey);
        if (st == null && app != null) {
            st = findStateByName(states, app.name());
        }
        if (st != null) {
            allowLocal(st.key, st.name);
            restoreEntry(st);
        } else if (app != null) {
            allowLocal(app.key(), app.name());
        }
    }

    /** Called by ElevatedActions (SYSTEM) after SoftwareOps.uninstall finishes or fails. */
    public static synchronized void afterUninstallAttempt(String appKey, boolean removed) {
        Map<String, SavedLockState> states = loadStates();
        SavedLockState st = findState(states, appKey);
        if (removed && st != null) {
            states.remove(st.key);
            saveStates(states);
            removeSpecIfMatching(st.key, st.name);
        } else if (!removed) {
            // Re-lock if still installed
            localAllowedUntil.clear();
            reconcileLocks();
        }
    }

    /** Called by WatchdogService (SYSTEM) fast loop to stop unauthorized elevated/CLI uninstallers. */
    public static void inspectProcessAsSystem(ProcessHandle p) {
        var info = p.info();
        String exe = info.command().orElse("").toLowerCase(Locale.ROOT);
        if (exe.isEmpty()) return;
        String name = exe.substring(Math.max(exe.lastIndexOf('\\'), exe.lastIndexOf('/')) + 1);
        if (name.equals("java.exe") || name.equals("javaw.exe")) return;
        String argsJoined = String.join(" ", info.arguments().orElse(new String[0]));
        String cmdline = (exe + " " + argsJoined).toLowerCase(Locale.ROOT);

        boolean uninstallerName = name.startsWith("unins") || name.startsWith("uninst") || name.startsWith("un_")
                || name.equals("au_.exe") || (name.endsWith(".tmp") && cmdline.contains("/uninst"))
                || (name.startsWith("_") && exe.contains("\\temp\\") && cmdline.contains("uninst"));
        boolean msiRemove = name.equals("msiexec.exe")
                && (cmdline.contains("/x") || cmdline.contains("-x") || cmdline.contains("/uninstall") || cmdline.contains("remove=all"));
        boolean wingetRemove = name.equals("winget.exe")
                && (cmdline.contains(" uninstall ") || cmdline.contains(" remove ") || cmdline.contains(" rm "));

        if (!msiRemove && !wingetRemove && !uninstallerName && !matchesAnyUninstallerExe(exe)) return;

        Map<String, SavedLockState> states = loadStates();
        List<ProtectedSpec> specs = loadSpecs();
        if (states.isEmpty() && specs.isEmpty()) return;

        // Check states first (exact exe, GUID, folder match)
        for (SavedLockState st : states.values()) {
            if (isTemporarilyAllowed(st.key, st.name, st.productCode)) continue;
            boolean hit = false;
            if (st.uninstallerExe != null && exe.equalsIgnoreCase(st.uninstallerExe)) hit = true;
            else if (msiRemove && st.productCode != null && cmdline.contains(st.productCode.toLowerCase(Locale.ROOT))) hit = true;
            else if (wingetRemove && matchesWingetTarget(cmdline, st.name, st.productCode)) hit = true;
            else if (uninstallerName && st.installDir != null && cmdline.contains(st.installDir.toLowerCase(Locale.ROOT))) hit = true;

            if (hit) {
                blockUnauthorizedProcess(p, st.name);
                return;
            }
        }

        // Also check winget/MSI against specs even if state scan hasn't finished yet
        if (wingetRemove || msiRemove) {
            for (ProtectedSpec spec : specs) {
                if (isTemporarilyAllowed(spec.key(), spec.name(), null)) continue;
                String code = guid(spec.key());
                boolean hit = (msiRemove && code != null && cmdline.contains(code.toLowerCase(Locale.ROOT)))
                        || (wingetRemove && matchesWingetTarget(cmdline, spec.name(), code));
                if (hit) {
                    blockUnauthorizedProcess(p, spec.name());
                    return;
                }
            }
        }
    }

    /** Interactive handler for `--uninstall-protected <appKey>` invoked from Windows Settings / Control Panel. */
    public static int runInteractiveProtectedUninstall(String appKey) {
        Map<String, SavedLockState> states = loadStates();
        SavedLockState st = findState(states, appKey);
        String displayName = st != null ? st.name : appKey;
        if (displayName.isBlank()) displayName = "this protected application";

        AgentConfig cfg = AgentConfig.load();
        boolean tamperActive = TamperGuard.isProtectedEffective(cfg);
        char[] verifiedPwd = new char[0];
        if (tamperActive || isKeyOrNameProtected(appKey, displayName)) {
            verifiedPwd = ProtectedApps.promptAndVerifyPassword(cfg, displayName);
            if (verifiedPwd == null) {
                return 1;
            }
        }

        String keyB64 = Base64.getEncoder().encodeToString((st != null ? st.key : appKey).getBytes(StandardCharsets.UTF_8));
        String resp = WatchdogService.sendControl("UNINSTALL_PREP:" + keyB64, verifiedPwd);
        Arrays.fill(verifiedPwd, '\0');

        String origCmd;
        if (resp != null && resp.startsWith("OK:")) {
            origCmd = new String(Base64.getDecoder().decode(resp.substring(3).trim()), StandardCharsets.UTF_8);
        } else if (resp != null && (resp.startsWith("DENIED:") || resp.startsWith("RATE_LIMITED:"))) {
            ProtectedApps.showNotice(resp.replaceFirst("^[A-Z_]+:", ""));
            return 1;
        } else {
            // Fallback (dev mode without watchdog daemon): read local state directly
            origCmd = st != null ? st.origUninstall : null;
            if (origCmd != null && (Autostart.isAdmin() || Elevation.isElevated()) && st != null) {
                restoreEntry(st);
            }
        }

        if (origCmd == null || origCmd.isBlank()) {
            ProtectedApps.showNotice("Could not find original uninstall command for " + displayName + ".");
            return 1;
        }

        try {
            launchShellCommandAndWait(origCmd);
        } catch (Exception e) {
            ProtectedApps.showNotice("Failed to launch uninstaller for " + displayName + ": " + e.getMessage());
            return 1;
        } finally {
            WatchdogService.sendControl("RESYNC_LOCKS", null);
        }
        return 0;
    }

    private static void launchShellCommandAndWait(String origCmd) throws Exception {
        String s = origCmd.trim();
        String exe;
        String argStr = "";
        if (s.startsWith("\"")) {
            int e = s.indexOf('"', 1);
            if (e > 0) {
                exe = s.substring(1, e).trim();
                argStr = s.substring(e + 1).trim();
            } else {
                exe = s.substring(1).trim();
            }
        } else {
            int sp = s.toLowerCase(Locale.ROOT).indexOf(".exe");
            if (sp > 0) {
                exe = s.substring(0, sp + 4).trim();
                argStr = s.substring(sp + 4).trim();
            } else {
                exe = s;
            }
        }
        if (exe.toLowerCase(Locale.ROOT).endsWith(".exe") || exe.toLowerCase(Locale.ROOT).equals("msiexec")) {
            String ps = "Start-Process -Wait -FilePath '" + exe.replace("'", "''") + "'"
                    + (argStr.isEmpty() ? "" : " -ArgumentList '" + argStr.replace("'", "''") + "'");
            Process proc = new ProcessBuilder("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps).start();
            proc.waitFor(30, TimeUnit.MINUTES);
        } else {
            Process proc = new ProcessBuilder("cmd.exe", "/c", origCmd).start();
            proc.waitFor(30, TimeUnit.MINUTES);
        }
    }

    // ------------------------------------------------------------------ internals

    private static void blockUnauthorizedProcess(ProcessHandle p, String appName) {
        try {
            WinNT.HANDLE h = Kernel32.INSTANCE.OpenProcess(0x0001 | 0x0800, false, (int) p.pid());
            if (h != null) {
                try { Kernel32.INSTANCE.TerminateProcess(h, 5); } finally { Kernel32.INSTANCE.CloseHandle(h); }
            }
        } catch (Throwable ignored) { }
        p.destroyForcibly();
        Log.info("AppLockGuard (SYSTEM): blocked unauthorized uninstall of " + appName + " (pid " + p.pid() + ")");
        try {
            Files.createDirectories(TamperGuard.vaultDir());
            Files.writeString(alertFile(), appName + "|" + System.currentTimeMillis(), StandardCharsets.UTF_8);
            TamperGuard.lockVaultAcl();
        } catch (Exception ignored) { }
    }

    private static void restoreEntry(SavedLockState st) {
        if (st == null) return;
        try {
            if (st.regHive != null && st.regPath != null && st.origUninstall != null && !st.origUninstall.isBlank()) {
                if ("HKU".equals(st.regHive)) unlockUserRegistryKey(st.regPath);
                WinReg.HKEY root = hiveRoot(st.regHive);
                if (Advapi32Util.registryKeyExists(root, st.regPath, st.regWow)) {
                    Advapi32Util.registrySetStringValue(root, st.regPath, "UninstallString", st.origUninstall, st.regWow);
                    if (st.origQuietUninstall != null && !st.origQuietUninstall.isBlank()) {
                        Advapi32Util.registrySetStringValue(root, st.regPath, "QuietUninstallString", st.origQuietUninstall, st.regWow);
                    }
                }
            }
        } catch (Exception e) {
            Log.warn("AppLockGuard: could not restore registry for " + st.name + ": " + e.getMessage());
        }
        if (st.folderLocked && st.installDir != null) {
            unlockAppFolderAcl(Path.of(st.installDir), st.uninstallerExe);
            st.folderLocked = false;
        }
    }

    private static boolean lockAppFolderAcl(Path dir, String uninstallerExe) {
        if (safeAppDir(dir.toString()) == null) return false;
        boolean ok = runIcacls(dir.toString(), "/deny", "*S-1-5-32-545:(DE,DC)");
        if (uninstallerExe != null && !uninstallerExe.isBlank() && Files.isRegularFile(Path.of(uninstallerExe))) {
            runIcacls(uninstallerExe, "/deny", "*S-1-5-32-545:(X,DE)");
        }
        return ok;
    }

    private static void unlockAppFolderAcl(Path dir, String uninstallerExe) {
        if (Files.exists(dir)) {
            runIcacls(dir.toString(), "/remove:d", "*S-1-5-32-545");
        }
        if (uninstallerExe != null && !uninstallerExe.isBlank() && Files.exists(Path.of(uninstallerExe))) {
            runIcacls(uninstallerExe, "/remove:d", "*S-1-5-32-545");
        }
    }

    private static void lockUserRegistryKey(String regPath) {
        // HKU\<SID>\... -> grant SYSTEM + Administrators FullControl; Users ReadKey only (removes SetValue/Delete).
        String psPath = "Registry::HKEY_USERS\\" + regPath.replace("'", "''");
        String cmd = "$p='" + psPath + "'; if(Test-Path $p){ $a=Get-Acl $p; "
                + "$a.SetAccessRuleProtection($true,$false); "
                + "$a.SetAccessRule((New-Object System.Security.AccessControl.RegistryAccessRule('NT AUTHORITY\\SYSTEM','FullControl','ContainerInherit,ObjectInherit','None','Allow'))); "
                + "$a.AddAccessRule((New-Object System.Security.AccessControl.RegistryAccessRule('BUILTIN\\Administrators','FullControl','ContainerInherit,ObjectInherit','None','Allow'))); "
                + "$a.AddAccessRule((New-Object System.Security.AccessControl.RegistryAccessRule('BUILTIN\\Users','ReadKey','ContainerInherit,ObjectInherit','None','Allow'))); "
                + "Set-Acl -Path $p -AclObject $a }";
        runPowerShell(cmd);
    }

    private static void unlockUserRegistryKey(String regPath) {
        String psPath = "Registry::HKEY_USERS\\" + regPath.replace("'", "''");
        String cmd = "$p='" + psPath + "'; if(Test-Path $p){ $a=Get-Acl $p; $a.SetAccessRuleProtection($false,$true); Set-Acl -Path $p -AclObject $a }";
        runPowerShell(cmd);
    }

    /** Validates that a folder is strictly an app-specific subdirectory, never an OS/shared root folder. */
    static String safeAppDir(String raw) {
        if (raw == null || raw.isBlank()) return null;
        String clean = raw.replace("\"", "").replace('/', '\\').trim().replaceAll("\\\\+$", "");
        if (clean.length() < 10) return null;
        Path p;
        try {
            p = Path.of(clean).toAbsolutePath().normalize();
        } catch (Exception e) {
            return null;
        }
        if (!Files.isDirectory(p) || p.getNameCount() < 3) return null;
        String low = p.toString().toLowerCase(Locale.ROOT);
        if (low.contains("\\windows") || low.endsWith("\\program files") || low.endsWith("\\program files (x86)")
                || low.endsWith("\\programdata") || low.endsWith("\\users") || low.endsWith("\\appdata")
                || low.endsWith("\\appdata\\local") || low.endsWith("\\appdata\\roaming")
                || low.endsWith("\\appdata\\local\\programs") || low.contains("\\urdms")) {
            return null;
        }
        // Reject exact %USERPROFILE%
        Path parent = p.getParent();
        if (parent != null && parent.getFileName() != null && parent.getFileName().toString().equalsIgnoreCase("users")) {
            return null;
        }
        return p.toString();
    }

    static String extractSafeUninstallerExe(String cmd) {
        if (cmd == null || cmd.isBlank()) return null;
        String s = cmd.trim();
        String p;
        if (s.startsWith("\"")) {
            int e = s.indexOf('"', 1);
            p = e > 0 ? s.substring(1, e) : s.substring(1);
        } else {
            int sp = s.toLowerCase(Locale.ROOT).indexOf(".exe");
            p = sp > 0 ? s.substring(0, sp + 4) : s.split("\\s+")[0];
        }
        String low = p.toLowerCase(Locale.ROOT);
        if (low.contains("\\windows\\") || low.endsWith("msiexec.exe") || low.endsWith("msiexec")
                || low.endsWith("cmd.exe") || low.endsWith("powershell.exe") || low.endsWith("rundll32.exe")
                || !low.endsWith(".exe")) {
            return null;
        }
        return Files.isRegularFile(Path.of(p)) ? p : null;
    }

    private static List<RegApp> scanAllHives() {
        List<RegApp> out = new ArrayList<>();
        readHive(WinReg.HKEY_LOCAL_MACHINE, "HKLM", WinNT.KEY_WOW64_64KEY, UNINSTALL_SUBPATH, "HKLM", out);
        readHive(WinReg.HKEY_LOCAL_MACHINE, "HKLM32", WinNT.KEY_WOW64_32KEY, UNINSTALL_SUBPATH, "HKLM32", out);
        try {
            for (String sid : Advapi32Util.registryGetKeys(WinReg.HKEY_USERS)) {
                if (!sid.startsWith("S-1-5-21-") || sid.endsWith("_Classes")) continue;
                readHive(WinReg.HKEY_USERS, "HKCU", 0, sid + "\\" + UNINSTALL_SUBPATH, "HKU", out);
            }
        } catch (Exception ignored) { }
        return out;
    }

    private static void readHive(WinReg.HKEY root, String matchPrefix, int wow, String uninstallPath,
                                 String actualHiveName, List<RegApp> out) {
        String[] subkeys;
        try {
            subkeys = Advapi32Util.registryGetKeys(root, uninstallPath, wow);
        } catch (Exception e) {
            return;
        }
        for (String sk : subkeys) {
            String fullSubpath = uninstallPath + "\\" + sk;
            try {
                Map<String, Object> v = Advapi32Util.registryGetValues(root, fullSubpath, wow);
                String name = str(v.get("DisplayName"));
                if (name == null || name.isBlank()) continue;
                if (v.get("SystemComponent") instanceof Integer i && i == 1) continue;
                if (str(v.get("ParentKeyName")) != null) continue;
                String unins = str(v.get("UninstallString"));
                if (unins == null) continue;
                String actualKey = ("HKU".equals(actualHiveName) ? "HKU\\" : matchPrefix + "\\")
                        + ("HKU".equals(actualHiveName) ? fullSubpath.substring(0, fullSubpath.indexOf('\\')) + "\\" + sk : sk);
                String matchKey = matchPrefix + "\\" + sk;
                out.add(new RegApp(matchKey, actualKey, actualHiveName, fullSubpath, wow,
                        name.trim(), str(v.get("InstallLocation")), unins, str(v.get("QuietUninstallString"))));
            } catch (Exception ignored) { }
        }
    }

    private static boolean matchesSpec(ProtectedSpec spec, RegApp ra) {
        if (!spec.key().isEmpty()) {
            if (spec.key().equalsIgnoreCase(ra.actualKey) || spec.key().equalsIgnoreCase(ra.matchKey)) return true;
        }
        return !spec.name().isEmpty() && spec.name().equalsIgnoreCase(ra.name);
    }

    private static boolean matchesWingetTarget(String cmdline, String appName, String productCode) {
        if (productCode != null && cmdline.contains(productCode.toLowerCase(Locale.ROOT))) return true;
        String nl = appName == null ? "" : appName.toLowerCase(Locale.ROOT).trim();
        if (nl.length() < 3) return false;
        if (cmdline.contains(nl)) return true;
        // Also match condensed publisher/app tokens (e.g. "Microsoft Visual Studio Code" vs "Microsoft.VisualStudioCode")
        String compact = nl.replaceAll("[^a-z0-9]", "");
        String cmdCompact = cmdline.replaceAll("[^a-z0-9]", "");
        return compact.length() >= 6 && cmdCompact.contains(compact);
    }

    private static boolean matchesAnyUninstallerExe(String exe) {
        for (SavedLockState st : loadStates().values()) {
            if (st.uninstallerExe != null && exe.equalsIgnoreCase(st.uninstallerExe)
                    && !isTemporarilyAllowed(st.key, st.name, st.productCode)) {
                return true;
            }
        }
        return false;
    }

    private static void allowLocal(String key, String name) {
        long until = System.currentTimeMillis() + ALLOW_MS;
        if (key != null) localAllowedUntil.put("key:" + key.toLowerCase(Locale.ROOT), until);
        if (name != null) localAllowedUntil.put("name:" + name.toLowerCase(Locale.ROOT), until);
    }

    private static void writeElevatedAllow(String appKey) {
        try {
            Files.createDirectories(TamperGuard.vaultDir());
            long exp = System.currentTimeMillis() + ALLOW_MS;
            String line = appKey + "|" + exp;
            Files.writeString(elevatedAllowFile(), line, StandardCharsets.UTF_8);
            TamperGuard.lockVaultAcl();
        } catch (Exception ignored) { }
    }

    private static boolean isTemporarilyAllowed(String key, String name, String productCode) {
        long now = System.currentTimeMillis();
        if (key != null) {
            Long u = localAllowedUntil.get("key:" + key.toLowerCase(Locale.ROOT));
            if (u != null && u > now) return true;
        }
        if (name != null) {
            Long u = localAllowedUntil.get("name:" + name.toLowerCase(Locale.ROOT));
            if (u != null && u > now) return true;
        }
        Path f = elevatedAllowFile();
        if (Files.isRegularFile(f)) {
            try {
                String[] parts = Files.readString(f, StandardCharsets.UTF_8).trim().split("\\|", 2);
                if (parts.length == 2 && Long.parseLong(parts[1]) > now) {
                    String ak = parts[0].trim();
                    if ((key != null && ak.equalsIgnoreCase(key))
                            || (productCode != null && ak.toLowerCase(Locale.ROOT).contains(productCode.toLowerCase(Locale.ROOT)))) {
                        return true;
                    }
                    // Also allow matching HKCU\Subkey vs HKU\<SID>\Subkey
                    int idx1 = ak.lastIndexOf('\\'), idx2 = key == null ? -1 : key.lastIndexOf('\\');
                    if (idx1 > 0 && idx2 > 0 && ak.substring(idx1).equalsIgnoreCase(key.substring(idx2))) return true;
                }
            } catch (Exception ignored) { }
        }
        return false;
    }

    private static void removeSpecIfMatching(String key, String name) {
        List<ProtectedSpec> specs = loadSpecs();
        if (specs.isEmpty()) return;
        ArrayNode arr = JSON.createArrayNode();
        for (ProtectedSpec s : specs) {
            boolean match = (!s.key().isEmpty() && s.key().equalsIgnoreCase(key)) || s.name().equalsIgnoreCase(name);
            if (!match) arr.addObject().put("key", s.key()).put("name", s.name());
        }
        try {
            Files.writeString(protectedAppsFile(), JSON.writeValueAsString(arr), StandardCharsets.UTF_8);
        } catch (Exception ignored) { }
    }

    private static SavedLockState findState(Map<String, SavedLockState> states, String key) {
        if (key == null || key.isBlank()) return null;
        SavedLockState exact = states.get(key);
        if (exact != null) return exact;
        for (SavedLockState st : states.values()) {
            if (key.equalsIgnoreCase(st.key)) return st;
            if (key.startsWith("HKCU\\") && st.key != null && st.key.endsWith("\\" + key.substring(5))) return st;
        }
        return null;
    }

    private static SavedLockState findStateByName(Map<String, SavedLockState> states, String name) {
        if (name == null || name.isBlank()) return null;
        for (SavedLockState st : states.values()) {
            if (name.equalsIgnoreCase(st.name)) return st;
        }
        return null;
    }

    private static String buildWrapperCmd(Path jar, String appKey) {
        String cmd = ProcessHandle.current().info().command().orElse("javaw.exe");
        Path p = Path.of(cmd);
        Path w = p.resolveSibling("javaw.exe");
        String javaw = Files.isRegularFile(w) ? w.toString() : p.toString();
        String safeKey = appKey.replace("\"", "");
        return "\"" + javaw + "\" --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir=\""
                + Autostart.tmpDir() + "\" -jar \"" + jar + "\" --uninstall-protected \"" + safeKey + "\"";
    }

    private static WinReg.HKEY hiveRoot(String hive) {
        return "HKU".equals(hive) ? WinReg.HKEY_USERS : WinReg.HKEY_LOCAL_MACHINE;
    }

    private static String guid(String s) {
        if (s == null) return null;
        Matcher m = GUID_PAT.matcher(s);
        return m.find() ? m.group().toLowerCase(Locale.ROOT) : null;
    }

    private static String str(Object o) { return o == null ? null : o.toString(); }

    private static boolean runIcacls(String target, String... args) {
        try {
            String[] cmd = new String[args.length + 2];
            cmd[0] = "icacls";
            cmd[1] = target;
            System.arraycopy(args, 0, cmd, 2, args.length);
            Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            p.getInputStream().readAllBytes();
            return p.waitFor(20, TimeUnit.SECONDS) && p.exitValue() == 0;
        } catch (Exception e) {
            return false;
        }
    }

    private static void runPowerShell(String script) {
        try {
            Process p = new ProcessBuilder("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script)
                    .redirectErrorStream(true).start();
            p.getInputStream().readAllBytes();
            p.waitFor(20, TimeUnit.SECONDS);
        } catch (Exception ignored) { }
    }
}
