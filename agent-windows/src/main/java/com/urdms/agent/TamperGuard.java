package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.sun.jna.Native;
import com.sun.jna.Pointer;
import com.sun.jna.platform.win32.AccCtrl;
import com.sun.jna.platform.win32.Advapi32;
import com.sun.jna.platform.win32.Kernel32;
import com.sun.jna.platform.win32.WinDef;
import com.sun.jna.platform.win32.WinNT;
import com.sun.jna.ptr.PointerByReference;
import com.sun.jna.win32.StdCallLibrary;
import com.sun.jna.win32.W32APIOptions;

import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.time.Duration;
import java.util.Arrays;
import java.util.Base64;
import java.util.Map;
import java.util.Objects;
import java.util.Properties;
import java.util.concurrent.TimeUnit;

/**
 * Per-PC uninstall password vault, verification (online + offline PBKDF2 fallback),
 * NTFS lockdown for %ProgramData%\URDMS\vault, and Win32 process DACL hardening against
 * Task Manager / taskkill by standard users.
 */
public final class TamperGuard {
    private static final ObjectMapper JSON = new ObjectMapper();
    private static final String PBKDF2_PREFIX = "urdms-pbkdf2";
    private static final int SDDL_REVISION_1 = 1;
    // SYSTEM & Builtin Administrators: Full Access; Authenticated Users: SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION only
    // (strips PROCESS_TERMINATE, PROCESS_SUSPEND_RESUME, PROCESS_VM_WRITE, WRITE_DAC, WRITE_OWNER).
    private static final String HARDENED_PROCESS_SDDL = "D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;0x101000;;;AU)";
    private static final int PROCESS_QUERY_ACCESS = 0x0400 | 0x1000; // PROCESS_QUERY_INFORMATION | PROCESS_QUERY_LIMITED_INFORMATION
    private static final int PROCESS_ACL_ACCESS = 0x00040000 | 0x00080000 | PROCESS_QUERY_ACCESS; // WRITE_DAC | WRITE_OWNER

    private TamperGuard() {}

    public enum VerifyStatus { OK, DENIED, RATE_LIMITED }

    public record VerifyResult(VerifyStatus status, boolean protectedMode, String message) {
        public boolean ok() { return status == VerifyStatus.OK; }
    }

    private interface AdvapiExt extends StdCallLibrary {
        AdvapiExt INSTANCE = Native.load("advapi32", AdvapiExt.class, W32APIOptions.DEFAULT_OPTIONS);

        boolean ConvertStringSecurityDescriptorToSecurityDescriptor(
                String stringSecurityDescriptor, int stringSDRevision,
                PointerByReference securityDescriptor, Pointer securityDescriptorSize);

        boolean GetSecurityDescriptorDacl(
                Pointer securityDescriptor, WinDef.BOOLByReference daclPresent,
                PointerByReference dacl, WinDef.BOOLByReference daclDefaulted);

        int SetSecurityInfo(
                WinNT.HANDLE handle, int objectType, int securityInfo,
                Pointer psidOwner, Pointer psidGroup, Pointer pDacl, Pointer pSacl);
    }

    private interface KernelExt extends StdCallLibrary {
        KernelExt INSTANCE = Native.load("kernel32", KernelExt.class, W32APIOptions.DEFAULT_OPTIONS);

        Pointer LocalFree(Pointer hMem);
    }

    public static Path vaultDir() { return AgentConfig.file().getParent().resolve("vault"); }

    public static Path guardFile() { return vaultDir().resolve("guard.dat"); }

    public static Path watchdogPortFile() { return vaultDir().resolve("watchdog.port"); }

    public static Path agentBackupFile() { return vaultDir().resolve("agent.bak"); }

    /** True if local guard vault currently records tamper protection as active. */
    public static boolean isProtectedLocal() {
        Path f = guardFile();
        if (!Files.exists(f)) return false;
        Properties p = loadProps(f);
        return Boolean.parseBoolean(p.getProperty("tamperProtected", "false"))
                && !p.getProperty("uninstallHash", "").isBlank();
    }

    public static String localHash() {
        Path f = guardFile();
        if (!Files.exists(f)) return "";
        return loadProps(f).getProperty("uninstallHash", "");
    }

    /** Checks live server status when paired & reachable, otherwise falls back to local guard.dat. */
    public static boolean isProtectedEffective(AgentConfig cfg) {
        if (cfg != null && cfg.isPaired()) {
            try {
                HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(3)).build();
                String base = cfg.serverUrl.trim().replaceAll("/+$", "");
                HttpResponse<String> res = http.send(HttpRequest.newBuilder(URI.create(base + "/api/agents/tamper-config"))
                        .timeout(Duration.ofSeconds(4))
                        .header("Authorization", "Bearer " + cfg.token)
                        .GET().build(), HttpResponse.BodyHandlers.ofString());
                if (res.statusCode() == 200) {
                    JsonNode j = JSON.readTree(res.body());
                    boolean prot = j.path("tamperProtected").asBoolean(false);
                    String hash = j.path("uninstallHash").asText("");
                    if (Autostart.isAdmin()) {
                        try { saveConfig(cfg, prot, hash); } catch (Exception ignored) { }
                    }
                    return prot;
                }
            } catch (Exception ignored) {
                // Offline fallback below
            }
        }
        return isProtectedLocal();
    }

    /** Called by SYSTEM / Administrator (WatchdogService or setup) to persist guard.dat + ACLs. */
    public static synchronized void saveConfig(AgentConfig cfg, boolean protectedFlag, String uninstallHash) throws IOException {
        Path dir = vaultDir();
        Files.createDirectories(dir);
        Properties p = new Properties();
        p.setProperty("tamperProtected", String.valueOf(protectedFlag && uninstallHash != null && !uninstallHash.isBlank()));
        p.setProperty("uninstallHash", uninstallHash == null ? "" : uninstallHash);
        Path tmp = dir.resolve("guard.dat.tmp");
        try (OutputStream out = Files.newOutputStream(tmp)) {
            p.store(out, "URDMS tamper protection vault");
        }
        Files.move(tmp, guardFile(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);

        if (cfg != null && cfg.isPaired()) {
            backupAgentConfig(cfg);
        }
        if (Autostart.isAdmin()) {
            lockVaultAcl();
            Path cfgFile = AgentConfig.file();
            if (Files.exists(cfgFile)) {
                if (protectedFlag) lockFileReadOnlyForUsers(cfgFile);
                else restoreUserWritableAcl(cfgFile);
            }
        }
    }

    public static void backupAgentConfig(AgentConfig cfg) {
        try {
            Path cfgFile = AgentConfig.file();
            if (Files.exists(cfgFile)) {
                Files.createDirectories(vaultDir());
                Files.copy(cfgFile, agentBackupFile(), StandardCopyOption.REPLACE_EXISTING);
            }
        } catch (Exception e) {
            Log.warn("backupAgentConfig failed: " + e.getMessage());
        }
    }

    public static void restoreAgentConfigIfMissing() {
        try {
            Path cfgFile = AgentConfig.file();
            Path bak = agentBackupFile();
            if (!Files.exists(cfgFile) && Files.exists(bak)) {
                Files.createDirectories(cfgFile.getParent());
                Files.copy(bak, cfgFile, StandardCopyOption.REPLACE_EXISTING);
                if (isProtectedLocal()) lockFileReadOnlyForUsers(cfgFile);
                Log.info("Restored agent.properties from tamper vault");
            }
        } catch (Exception e) {
            Log.warn("restoreAgentConfigIfMissing failed: " + e.getMessage());
        }
    }

    /** Removes vault files and unlocks agent.properties during authorized uninstall or unpair. */
    public static void clearForUninstall() {
        try {
            Path cfgFile = AgentConfig.file();
            if (Files.exists(cfgFile)) restoreUserWritableAcl(cfgFile);
            Path dir = vaultDir();
            if (Files.isDirectory(dir)) {
                runIcacls(dir, "/inheritance:r", "/grant:r", "*S-1-5-18:(OI)(CI)F", "*S-1-5-32-544:(OI)(CI)F");
                Files.deleteIfExists(guardFile());
                Files.deleteIfExists(watchdogPortFile());
                Files.deleteIfExists(agentBackupFile());
                try { Files.deleteIfExists(dir); } catch (IOException ignored) { }
            }
        } catch (Exception e) {
            Log.warn("clearForUninstall: " + e.getMessage());
        }
    }

    public static void lockVaultAcl() {
        try {
            Path dir = vaultDir();
            Files.createDirectories(dir);
            // SYSTEM + Administrators get Full Control; Users get Read & Execute only (cannot modify or delete vault files).
            runIcacls(dir, "/inheritance:r", "/grant:r", "*S-1-5-18:(OI)(CI)F",
                    "*S-1-5-32-544:(OI)(CI)F", "*S-1-5-32-545:(OI)(CI)RX");
        } catch (Exception e) {
            Log.warn("lockVaultAcl: " + e.getMessage());
        }
    }

    public static void lockFileReadOnlyForUsers(Path file) {
        runIcacls(file, "/inheritance:r", "/grant:r", "*S-1-5-18:F",
                "*S-1-5-32-544:F", "*S-1-5-32-545:R");
    }

    public static void restoreUserWritableAcl(Path file) {
        runIcacls(file, "/inheritance:r", "/grant:r", "*S-1-5-18:F",
                "*S-1-5-32-544:F", "*S-1-5-32-545:M");
    }

    /** Verifies a candidate password against the live server first, then offline guard.dat PBKDF2 verifier. */
    public static VerifyResult verify(AgentConfig cfg, char[] candidate) {
        return verify(cfg, candidate, false);
    }

    public static final String NO_PASSWORD_MSG =
            "No uninstall password has been set for this PC, so it cannot be changed from here. Ask your administrator to set one in the admin panel.";

    /**
     * @param requirePassword when true (a client, not an admin, is acting) "no password set" is a refusal
     *                        instead of a free pass.
     */
    public static VerifyResult verify(AgentConfig cfg, char[] candidate, boolean requirePassword) {
        char[] copy = candidate == null ? new char[0] : Arrays.copyOf(candidate, candidate.length);
        try {
            if (cfg != null && cfg.isPaired()) {
                try {
                    String base = cfg.serverUrl.trim().replaceAll("/+$", "");
                    String body = JSON.writeValueAsString(Map.of("password", new String(copy)));
                    HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(4)).build();
                    HttpResponse<String> res = http.send(HttpRequest.newBuilder(URI.create(base + "/api/agents/verify-uninstall"))
                            .timeout(Duration.ofSeconds(8))
                            .header("Content-Type", "application/json")
                            .header("Authorization", "Bearer " + cfg.token)
                            .POST(HttpRequest.BodyPublishers.ofString(body)).build(), HttpResponse.BodyHandlers.ofString());
                    if (res.statusCode() == 200) {
                        JsonNode j = JSON.readTree(res.body());
                        boolean prot = j.path("protected").asBoolean(false);
                        if (j.path("ok").asBoolean(false)) {
                            if (requirePassword && !prot) {
                                return new VerifyResult(VerifyStatus.DENIED, false, NO_PASSWORD_MSG);
                            }
                            return new VerifyResult(VerifyStatus.OK, prot, "Verified with server");
                        }
                    } else if (res.statusCode() == 403) {
                        JsonNode j = JSON.readTree(res.body());
                        return new VerifyResult(VerifyStatus.DENIED, true,
                                j.path("error").asText("Incorrect uninstall password"));
                    } else if (res.statusCode() == 429) {
                        return new VerifyResult(VerifyStatus.RATE_LIMITED, true,
                                "Too many incorrect password attempts. Try again later.");
                    }
                } catch (Exception ignored) {
                    // Offline or transient network failure: fall back cleanly to local vault hash.
                }
            }

            if (!isProtectedLocal()) {
                if (requirePassword) return new VerifyResult(VerifyStatus.DENIED, false, NO_PASSWORD_MSG);
                return new VerifyResult(VerifyStatus.OK, false, "Tamper protection not enabled");
            }
            if (copy.length > 0 && verifyPbkdf2(copy, localHash())) {
                return new VerifyResult(VerifyStatus.OK, true, "Verified offline");
            }
            return new VerifyResult(VerifyStatus.DENIED, true, "Incorrect uninstall password");
        } finally {
            Arrays.fill(copy, '\0');
        }
    }

    public static boolean verifyPbkdf2(char[] raw, String stored) {
        if (raw == null || raw.length == 0 || stored == null || stored.isBlank()) return false;
        String[] parts = stored.trim().split("\\$");
        if (parts.length != 4 || !PBKDF2_PREFIX.equals(parts[0])) return false;
        try {
            int iters = Integer.parseInt(parts[1]);
            if (iters < 10_000 || iters > 2_000_000) return false;
            Base64.Decoder dec = Base64.getDecoder();
            byte[] salt = dec.decode(parts[2]);
            byte[] expected = dec.decode(parts[3]);
            PBEKeySpec spec = new PBEKeySpec(raw, salt, iters, expected.length * 8);
            try {
                byte[] actual = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).getEncoded();
                return MessageDigest.isEqual(actual, expected);
            } finally {
                spec.clearPassword();
            }
        } catch (Exception e) {
            return false;
        }
    }

    /** Strips PROCESS_TERMINATE / WRITE_DAC for standard users on this process. */
    public static boolean hardenCurrentProcess() {
        return hardenProcessHandle(Kernel32.INSTANCE.GetCurrentProcess(), false);
    }

    /** Hardens a target PID's DACL (and changes owner to SYSTEM when called as SYSTEM/Admin). */
    public static boolean hardenProcessPid(long pid, boolean takeOwnershipToSystem) {
        int access = takeOwnershipToSystem ? PROCESS_ACL_ACCESS : WinNT.WRITE_DAC | PROCESS_QUERY_ACCESS;
        WinNT.HANDLE h = Kernel32.INSTANCE.OpenProcess(access, false, (int) pid);
        if (h == null) return false;
        try {
            return hardenProcessHandle(h, takeOwnershipToSystem);
        } finally {
            Kernel32.INSTANCE.CloseHandle(h);
        }
    }

    private static boolean hardenProcessHandle(WinNT.HANDLE hProcess, boolean takeOwnershipToSystem) {
        Pointer sdPtr = null;
        WinNT.PSIDByReference systemSidRef = new WinNT.PSIDByReference();
        try {
            PointerByReference sdRef = new PointerByReference();
            if (!AdvapiExt.INSTANCE.ConvertStringSecurityDescriptorToSecurityDescriptor(
                    HARDENED_PROCESS_SDDL, SDDL_REVISION_1, sdRef, null)) {
                return false;
            }
            sdPtr = sdRef.getValue();
            WinDef.BOOLByReference present = new WinDef.BOOLByReference();
            WinDef.BOOLByReference defaulted = new WinDef.BOOLByReference();
            PointerByReference daclRef = new PointerByReference();
            if (!AdvapiExt.INSTANCE.GetSecurityDescriptorDacl(sdPtr, present, daclRef, defaulted)
                    || !present.getValue().booleanValue() || daclRef.getValue() == null) {
                return false;
            }
            int flags = WinNT.DACL_SECURITY_INFORMATION | WinNT.PROTECTED_DACL_SECURITY_INFORMATION;
            Pointer ownerPtr = null;
            if (takeOwnershipToSystem && Advapi32.INSTANCE.ConvertStringSidToSid("S-1-5-18", systemSidRef)) {
                ownerPtr = systemSidRef.getValue().getPointer();
                flags |= WinNT.OWNER_SECURITY_INFORMATION;
            }
            int rc = AdvapiExt.INSTANCE.SetSecurityInfo(
                    hProcess, AccCtrl.SE_OBJECT_TYPE.SE_KERNEL_OBJECT, flags,
                    ownerPtr, null, daclRef.getValue(), null);
            return rc == 0;
        } catch (Throwable t) {
            return false;
        } finally {
            if (sdPtr != null) try { KernelExt.INSTANCE.LocalFree(sdPtr); } catch (Throwable ignored) { }
            if (systemSidRef.getValue() != null) {
                try { KernelExt.INSTANCE.LocalFree(systemSidRef.getValue().getPointer()); } catch (Throwable ignored) { }
            }
        }
    }

    public static void enablePrivilege(String name) {
        WinNT.HANDLEByReference tok = new WinNT.HANDLEByReference();
        try {
            if (!Advapi32.INSTANCE.OpenProcessToken(Kernel32.INSTANCE.GetCurrentProcess(),
                    WinNT.TOKEN_ADJUST_PRIVILEGES | WinNT.TOKEN_QUERY, tok)) return;
            WinNT.LUID luid = new WinNT.LUID();
            if (!Advapi32.INSTANCE.LookupPrivilegeValue(null, name, luid)) return;
            WinNT.TOKEN_PRIVILEGES tp = new WinNT.TOKEN_PRIVILEGES(1);
            tp.Privileges[0] = new WinNT.LUID_AND_ATTRIBUTES(luid, new WinDef.DWORD(WinNT.SE_PRIVILEGE_ENABLED));
            Advapi32.INSTANCE.AdjustTokenPrivileges(tok.getValue(), false, tp, 0, null, null);
        } catch (Throwable ignored) {
        } finally {
            if (tok.getValue() != null) try { Kernel32.INSTANCE.CloseHandle(tok.getValue()); } catch (Throwable ignored) { }
        }
    }

    /** Reads a single password line from stdin cleanly (avoids passing secrets via CLI arguments). */
    public static char[] readPasswordFromStdin() throws IOException {
        InputStream in = System.in;
        ByteArrayOutputStream buf = new ByteArrayOutputStream();
        int b;
        while ((b = in.read()) != -1) {
            if (b == '\n') break;
            if (b != '\r') buf.write(b);
            if (buf.size() > 512) break;
        }
        byte[] raw = buf.toByteArray();
        try {
            return new String(raw, StandardCharsets.UTF_8).toCharArray();
        } finally {
            Arrays.fill(raw, (byte) 0);
        }
    }

    private static Properties loadProps(Path file) {
        Properties p = new Properties();
        try (InputStream in = Files.newInputStream(file)) {
            p.load(in);
        } catch (IOException ignored) { }
        return p;
    }

    private static void runIcacls(Path target, String... args) {
        try {
            String[] cmd = new String[args.length + 2];
            cmd[0] = "icacls";
            cmd[1] = Objects.requireNonNull(target).toString();
            System.arraycopy(args, 0, cmd, 2, args.length);
            Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            p.getInputStream().readAllBytes();
            p.waitFor(15, TimeUnit.SECONDS);
        } catch (Exception e) {
            Log.warn("icacls failed: " + e.getMessage());
        }
    }
}
