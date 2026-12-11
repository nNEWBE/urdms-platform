package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.sun.jna.Native;
import com.sun.jna.platform.win32.Kernel32;
import com.sun.jna.platform.win32.WinNT;
import com.sun.jna.win32.StdCallLibrary;

import javax.swing.*;
import java.awt.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;
import java.util.List;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Keeps students from removing the software the lab depends on.
 *
 * The admin marks installed apps as protected (console: Software tab, lock icon). This class watches for new
 * processes; when one is an uninstaller of a protected app (the app's own UninstallString program, an
 * {@code msiexec /x} of its product code, or an Inno/NSIS helper that runs from its install folder) it is
 * suspended at once and a password box is shown. The PC's uninstall password (set by the admin in the console)
 * resumes it for ten minutes; anything else ends the uninstaller.
 *
 * Limits, on purpose stated plainly: this stops accidental and casual removal. It can only see and stop
 * processes the agent is allowed to open, so for uninstallers that run elevated the agent itself must run as
 * administrator (install-autostart.cmd or the all-users installer). It does not defend against someone who
 * deletes the files by hand as an administrator or boots another system.
 */
public final class ProtectedApps {
    private ProtectedApps() {}

    private static final ObjectMapper JSON = new ObjectMapper();
    private static final long ALLOW_MILLIS = 10 * 60_000L;

    record Entry(String key, String name) {}

    private interface Ntdll extends StdCallLibrary {
        Ntdll I = Native.load("ntdll", Ntdll.class);
        int NtSuspendProcess(WinNT.HANDLE h);
        int NtResumeProcess(WinNT.HANDLE h);
    }

    private static volatile List<Entry> entries = List.of();
    private static volatile boolean watching;
    private static final Map<String, Long> allowedUntil = new ConcurrentHashMap<>();
    private static volatile long allowAllUntil;
    private static volatile long lastAlertTs;
    private static final Object PROMPT = new Object();

    private static Path file() { return AppLockGuard.protectedAppsFile(); }

    /** Loads the saved list (so protection holds while the server is unreachable) and starts watching. */
    public static void init() {
        try {
            if (Files.isRegularFile(file())) apply(JSON.readTree(Files.readString(file(), StandardCharsets.UTF_8)), false);
        } catch (Exception e) {
            Log.warn("Protected apps: could not read the saved list: " + e.getMessage());
        }
    }

    /** Called with the server's list whenever it changes (welcome and tamper_config messages). */
    public static void update(JsonNode list) {
        if (list == null || !list.isArray()) return;
        apply(list, true);
    }

    private static synchronized void apply(JsonNode list, boolean save) {
        List<Entry> next = new ArrayList<>();
        for (JsonNode n : list) {
            String name = n.path("name").asText("").trim();
            if (!name.isEmpty()) next.add(new Entry(n.path("key").asText("").trim(), name));
        }
        entries = List.copyOf(next);
        cachedAt = 0;
        if (save && Files.isWritable(file().getParent())) {
            try {
                Files.createDirectories(file().getParent());
                Files.writeString(file(), JSON.writeValueAsString(list), StandardCharsets.UTF_8);
            } catch (Exception e) {
                Log.warn("Protected apps: could not save the list: " + e.getMessage());
            }
        }
        Log.info("Protected apps: " + next.size() + " app(s) locked against uninstall.");
        if (!next.isEmpty() && !watching) startWatcher();
    }

    /** An admin command is uninstalling this app on purpose: let its uninstaller through. */
    public static void allowKey(String appKey) {
        if (appKey != null) allowedUntil.put("key:" + appKey.toLowerCase(Locale.ROOT), System.currentTimeMillis() + ALLOW_MILLIS);
    }

    /** An admin command that cannot name the app (winget by id): let any uninstaller through for a few minutes. */
    public static void allowAll(int seconds) {
        allowAllUntil = System.currentTimeMillis() + seconds * 1000L;
    }

    // ------------------------------------------------------------------ watching

    private static synchronized void startWatcher() {
        if (watching) return;
        watching = true;
        Thread t = new Thread(ProtectedApps::watchLoop, "protected-apps");
        t.setDaemon(true);
        t.start();
    }

    private record Target(Entry entry, InstalledApps.App app, String uninstallExe, String productCode, String installDir) {}

    private static volatile List<Target> cachedTargets = List.of();
    private static volatile long cachedAt;

    /** Resolves the protected entries against the registry (cached: scanning is not free). */
    private static List<Target> targets() {
        long now = System.currentTimeMillis();
        if (now - cachedAt < 20_000) return cachedTargets;
        List<Target> out = new ArrayList<>();
        try {
            List<InstalledApps.App> apps = InstalledApps.scan();
            for (Entry e : entries) {
                for (InstalledApps.App a : apps) {
                    boolean same = (!e.key().isEmpty() && a.key().equalsIgnoreCase(e.key())) || a.name().equalsIgnoreCase(e.name());
                    if (!same) continue;
                    String exe = firstProgram(a.uninstallString());
                    String exe2 = firstProgram(a.quietUninstallString());
                    String code = guid(a.uninstallString());
                    if (code == null) code = guid(a.key());
                    String dir = a.installLocation() == null ? "" : a.installLocation().replace("\"", "").trim();
                    if (dir.length() < 6) dir = "";
                    if (exe != null && exe2 != null && !exe.equals(exe2)) out.add(new Target(e, a, exe2, code, dir));
                    out.add(new Target(e, a, exe, code, dir));
                }
            }
        } catch (Exception ex) {
            Log.warn("Protected apps: registry scan failed: " + ex.getMessage());
        }
        cachedTargets = out;
        cachedAt = now;
        return out;
    }

    private static String firstProgram(String cmd) {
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
        if (low.endsWith("msiexec.exe") || low.endsWith("msiexec") || low.endsWith("cmd.exe") || low.endsWith("rundll32.exe")) return null;
        return low;
    }

    private static String guid(String s) {
        if (s == null) return null;
        var m = java.util.regex.Pattern.compile("\\{[0-9A-Fa-f-]{36}\\}").matcher(s);
        return m.find() ? m.group().toLowerCase(Locale.ROOT) : null;
    }

    private static void watchLoop() {
        Set<Long> seen = new HashSet<>();
        ProcessHandle.allProcesses().forEach(p -> seen.add(p.pid()));
        Log.info("Protected apps: watching for uninstallers.");
        while (true) {
            try {
                Thread.sleep(400);
                checkWatchdogAlert();
                if (entries.isEmpty()) continue;
                Set<Long> now = new HashSet<>();
                List<ProcessHandle> fresh = new ArrayList<>();
                ProcessHandle.allProcesses().forEach(p -> {
                    now.add(p.pid());
                    if (!seen.contains(p.pid())) fresh.add(p);
                });
                seen.retainAll(now);
                seen.addAll(now);
                for (ProcessHandle p : fresh) inspect(p);
            } catch (InterruptedException e) {
                return;
            } catch (Throwable t) {
                Log.warn("Protected apps: watcher error: " + t);
            }
        }
    }

    private static void inspect(ProcessHandle p) {
        if (System.currentTimeMillis() < allowAllUntil) return;
        var info = p.info();
        String exe = info.command().orElse("").toLowerCase(Locale.ROOT);
        if (exe.isEmpty()) return;
        String name = exe.substring(Math.max(exe.lastIndexOf('\\'), exe.lastIndexOf('/')) + 1);
        String cmdline = (exe + " " + String.join(" ", info.arguments().orElse(new String[0]))).toLowerCase(Locale.ROOT);
        boolean uninstallerName = name.startsWith("unins") || name.startsWith("uninst") || name.startsWith("un_") || name.equals("au_.exe")
                || name.endsWith(".tmp") || name.startsWith("_");
        boolean msiRemove = name.equals("msiexec.exe") && (cmdline.contains("/x") || cmdline.contains("-x") || cmdline.contains("/uninstall") || cmdline.contains("remove=all"));
        boolean wingetRemove = name.equals("winget.exe") && (cmdline.contains(" uninstall ") || cmdline.contains(" remove ") || cmdline.contains(" rm "));
        for (Target t : targets()) {
            if (t.entry().name().toLowerCase(Locale.ROOT).contains("urdms")) continue;
            boolean hit = false;
            if (t.uninstallExe() != null && exe.equals(t.uninstallExe())) hit = true;
            else if (msiRemove && t.productCode() != null && cmdline.contains(t.productCode())) hit = true;
            else if (wingetRemove && (cmdline.contains(t.app().name().toLowerCase(Locale.ROOT)) || (t.productCode() != null && cmdline.contains(t.productCode())))) hit = true;
            else if (uninstallerName && !t.installDir().isEmpty() && cmdline.contains(t.installDir().toLowerCase(Locale.ROOT))) hit = true;
            if (!hit) continue;
            Long until = allowedUntil.get("key:" + t.app().key().toLowerCase(Locale.ROOT));
            Long untilName = allowedUntil.get("name:" + t.app().name().toLowerCase(Locale.ROOT));
            long nowMs = System.currentTimeMillis();
            if ((until != null && until > nowMs) || (untilName != null && untilName > nowMs)) return;
            guard(p, t.app().name());
            return;
        }
    }

    // ------------------------------------------------------------------ the gate

    private static void guard(ProcessHandle p, String appName) {
        WinNT.HANDLE h = Kernel32.INSTANCE.OpenProcess(0x0800 | 0x0001, false, (int) p.pid());
        boolean suspended = false;
        if (h != null) {
            try { suspended = Ntdll.I.NtSuspendProcess(h) == 0; } catch (Throwable t) { Log.warn("Protected apps: could not suspend: " + t); }
        }
        final WinNT.HANDLE handle = h;
        final boolean wasSuspended = suspended;
        Log.info("Protected apps: stopped an uninstaller of " + appName + " (pid " + p.pid() + ")");
        Thread t = new Thread(() -> {
            boolean ok;
            synchronized (PROMPT) {
                // An earlier prompt for the same app may already have unlocked it.
                Long until = allowedUntil.get("name:" + appName.toLowerCase(Locale.ROOT));
                ok = until != null && until > System.currentTimeMillis();
                if (!ok) ok = askPassword(appName);
            }
            if (ok) {
                allowedUntil.put("name:" + appName.toLowerCase(Locale.ROOT), System.currentTimeMillis() + ALLOW_MILLIS);
                Log.info("Protected apps: password accepted, " + appName + " may be uninstalled for 10 minutes.");
                if (handle != null && wasSuspended) {
                    try { Ntdll.I.NtResumeProcess(handle); } catch (Throwable ignored) { }
                }
            } else {
                p.destroyForcibly();
                Log.info("Protected apps: uninstall of " + appName + " blocked.");
                if (handle != null && wasSuspended) {
                    try { Ntdll.I.NtResumeProcess(handle); } catch (Throwable ignored) { } // lets it die cleanly
                }
            }
            if (handle != null) Kernel32.INSTANCE.CloseHandle(handle);
        }, "protected-apps-prompt");
        t.setDaemon(true);
        t.start();
    }

    /** Prompts the user and returns the verified password (caller zeroes), or null on cancel/failure. */
    public static char[] promptAndVerifyPassword(AgentConfig cfg, String appName) {
        if (!TamperGuard.isProtectedEffective(cfg)) {
            note(appName + " is protected by the lab administrator and cannot be uninstalled here.\nAsk the administrator.");
            return null;
        }
        for (int attempt = 1; attempt <= 3; attempt++) {
            char[] pw = prompt(appName, attempt);
            if (pw == null) return null;
            TamperGuard.VerifyResult r = TamperGuard.verify(cfg, pw);
            if (r.ok()) return pw;
            Arrays.fill(pw, '\0');
            if (r.status() == TamperGuard.VerifyStatus.RATE_LIMITED) {
                note("Too many wrong passwords. Try again later.");
                return null;
            }
        }
        note("Wrong password. " + appName + " was not uninstalled.");
        return null;
    }

    public static void showNotice(String text) { note(text); }

    private static void checkWatchdogAlert() {
        try {
            Path af = AppLockGuard.alertFile();
            if (!Files.isRegularFile(af)) return;
            String raw = Files.readString(af, StandardCharsets.UTF_8).trim();
            String[] parts = raw.split("\\|", 2);
            if (parts.length != 2) return;
            long ts = Long.parseLong(parts[1]);
            if (ts > lastAlertTs && System.currentTimeMillis() - ts < 15_000L) {
                lastAlertTs = ts;
                note(parts[0] + " is locked by the lab administrator and cannot be uninstalled without the uninstall password.");
            }
        } catch (Exception ignored) { }
    }

    /** Modal, always-on-top password box. Three tries; true only when the PC's uninstall password matched. */
    private static boolean askPassword(String appName) {
        AgentConfig cfg = AgentConfig.load();
        if (!TamperGuard.isProtectedEffective(cfg)) {
            note(appName + " is protected by the lab administrator and cannot be uninstalled here.\n"
                    + "Ask the administrator.");
            return false;
        }
        for (int attempt = 1; attempt <= 3; attempt++) {
            char[] pw = prompt(appName, attempt);
            if (pw == null) return false;
            try {
                TamperGuard.VerifyResult r = TamperGuard.verify(cfg, pw);
                if (r.ok()) return true;
                if (r.status() == TamperGuard.VerifyStatus.RATE_LIMITED) {
                    note("Too many wrong passwords. Try again later.");
                    return false;
                }
            } finally {
                Arrays.fill(pw, '\0');
            }
        }
        note("Wrong password. " + appName + " was not uninstalled.");
        return false;
    }

    private static char[] prompt(String appName, int attempt) {
        final char[][] result = {null};
        try {
            SwingUtilities.invokeAndWait(() -> {
                JPasswordField field = new JPasswordField(24);
                char echo = field.getEchoChar();
                field.setPreferredSize(new Dimension(320, 30));
                JCheckBox show = new JCheckBox("Show password");
                show.setFocusPainted(false);
                show.addActionListener(e -> field.setEchoChar(show.isSelected() ? (char) 0 : echo));

                JLabel msg = new JLabel("<html><div style='width:320px'><b>" + html(appName)
                        + "</b> is protected by the lab administrator.<br>"
                        + "Enter the administrator password to authorize uninstall."
                        + (attempt > 1 ? "<br><br><font color='#c0392b'><b>Incorrect password, please try again.</b></font>" : "")
                        + "</div></html>");

                JPanel inputBox = new JPanel(new BorderLayout(0, 6));
                inputBox.add(field, BorderLayout.CENTER);
                inputBox.add(show, BorderLayout.SOUTH);

                JPanel panel = new JPanel(new BorderLayout(0, 12));
                panel.add(msg, BorderLayout.NORTH);
                panel.add(inputBox, BorderLayout.CENTER);

                JOptionPane pane = new JOptionPane(panel, JOptionPane.WARNING_MESSAGE, JOptionPane.OK_CANCEL_OPTION);
                JDialog dialog = pane.createDialog("URDMS — Protected Software");
                dialog.setAlwaysOnTop(true);
                dialog.addWindowFocusListener(new java.awt.event.WindowAdapter() {
                    @Override public void windowGainedFocus(java.awt.event.WindowEvent e) { field.requestFocusInWindow(); }
                });
                dialog.setVisible(true);
                Object v = pane.getValue();
                if (v instanceof Integer i && i == JOptionPane.OK_OPTION) result[0] = field.getPassword();
                dialog.dispose();
            });
        } catch (Exception e) {
            Log.warn("Protected apps: password box failed: " + e);
        }
        return result[0];
    }

    private static void note(String text) {
        try {
            SwingUtilities.invokeLater(() -> {
                JOptionPane pane = new JOptionPane(text, JOptionPane.INFORMATION_MESSAGE);
                JDialog d = pane.createDialog("URDMS");
                d.setAlwaysOnTop(true);
                d.setVisible(true);
            });
        } catch (Exception ignored) { }
    }

    private static String html(String s) {
        return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
    }
}
