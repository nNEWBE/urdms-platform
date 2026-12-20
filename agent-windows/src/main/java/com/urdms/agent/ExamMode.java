package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.sun.jna.platform.win32.Advapi32Util;
import com.sun.jna.platform.win32.WinReg;

import javax.swing.*;
import java.awt.*;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;
import java.util.List;
import java.util.concurrent.*;

/**
 * Exam mode on the student PC (user-level half): a kiosk lock enforced by {@link ExamEnforcer}, per-user Windows
 * policies, a monitored-exam banner, live violation reports to the server, and automatic resume after a restart.
 * The machine-wide half (hosts, firewall, browser policies) is {@link ExamSystem}.
 */
public final class ExamMode {
    private ExamMode() {}

    static final ObjectMapper JSON = new ObjectMapper();
    private static AgentConfig cfg;
    static volatile ObjectNode state;
    private static volatile ExamEnforcer enforcer;
    private static final ScheduledExecutorService timers = Executors.newScheduledThreadPool(2, r -> { Thread t = new Thread(r, "exam-timer"); t.setDaemon(true); return t; });
    private static ScheduledFuture<?> endTimer;
    private static JWindow banner;
    private static JLabel bannerText;
    private static final Deque<Map<String, Object>> outbox = new ConcurrentLinkedDeque<>();
    private static boolean flusherStarted;
    private static final Map<String, Integer> counts = new ConcurrentHashMap<>();

    static Path dir() {
        Path d = Path.of(System.getenv().getOrDefault("ProgramData", "C:\\ProgramData"), "URDMS", "exam-user");
        try { Files.createDirectories(d); } catch (Exception ignored) { }
        return d;
    }
    static Path stateFile() { return dir().resolve("state.json"); }
    static Path backupFile() { return dir().resolve("hkcu-backup.json"); }
    static Path aliveFile() { return dir().resolve("alive"); }

    public static boolean active() { return state != null; }

    // ------------------------------------------------------------------ commands

    public static synchronized Object command(AgentConfig c, String action, JsonNode a) throws Exception {
        cfg = c;
        switch (action) {
            case "exam_start": return start(a, false);
            case "exam_stop": return stop("administrator ended the exam");
            case "exam_notice": {
                String t = a.path("text").asText("");
                SwingUtilities.invokeLater(() -> JOptionPane.showMessageDialog(null, t, "Exam notice", JOptionPane.WARNING_MESSAGE));
                return "Shown";
            }
            default: {
                Map<String, Object> m = new LinkedHashMap<>();
                m.put("active", active());
                m.put("examId", state == null ? null : state.path("examId").asText());
                m.put("endsAt", state == null ? 0 : state.path("endsAt").asLong());
                m.put("systemLock", ExamSystem.isApplied());
                m.put("elevated", Elevation.isElevated() || Elevation.taskExists());
                m.put("violations", counts);
                return m;
            }
        }
    }

    /** Called when the agent starts: resumes a running exam, or cleans up after one that ended while the agent was down. */
    public static synchronized void resume(AgentConfig c) {
        cfg = c;
        try {
            if (Files.exists(stateFile())) {
                ObjectNode st = (ObjectNode) JSON.readTree(Files.readString(stateFile()));
                long ends = st.path("endsAt").asLong(0);
                if (ends > 0 && System.currentTimeMillis() > ends) {
                    state = st;
                    stop("exam time ended while the PC was off");
                    return;
                }
                long lastAlive = Files.exists(aliveFile()) ? Long.parseLong(Files.readString(aliveFile()).trim()) : 0;
                long gap = lastAlive == 0 ? 0 : (System.currentTimeMillis() - lastAlive) / 1000;
                start(st, true);
                if (gap > 15) {
                    boolean rebooted = SystemInfo.uptimeSeconds() < gap + 30;
                    violation(rebooted ? "PC_RESTARTED" : "AGENT_KILLED", "high", (rebooted ? "The PC was restarted or shut down" : "The agent process was stopped")
                            + " during the exam (it was not running for " + gap + " s). The lock was restored automatically.");
                }
            } else {
                if (Files.exists(backupFile())) restoreHkcu(); // an earlier exam was torn down half-way
                ExamEnforcer.showTaskbar(); // older agents hid it during exams; never leave a PC without one
            }
        } catch (Throwable t) {
            Log.warn("Exam resume failed: " + t.getMessage());
        }
    }

    private static Object start(JsonNode a, boolean resuming) throws Exception {
        if (!resuming && state != null && enforcer != null && state.path("examId").asText().equals(a.path("examId").asText())) {
            return Map.of("summary", "Exam mode already running on this PC", "examId", state.path("examId").asText(), "systemLock", ExamSystem.isApplied());
        }
        if (state != null && enforcer != null) stopEnforcement();
        ExamEnforcer.showTaskbar();
        ObjectNode st = a.deepCopy() instanceof ObjectNode o ? o : JSON.createObjectNode();
        long dur = a.path("durationMinutes").asLong(0);
        if (!st.has("endsAtMs") && dur > 0) st.put("endsAtMs", System.currentTimeMillis() + dur * 60_000);
        st.put("endsAt", st.path("endsAtMs").asLong(st.path("endsAt").asLong(0)));
        if (!st.has("examId")) st.put("examId", UUID.randomUUID().toString());
        state = st;
        counts.clear();
        Files.writeString(stateFile(), JSON.writeValueAsString(st));
        if (!resuming) launchApps(st.path("launch"));
        applyHkcu(st);
        enforcer = new ExamEnforcer(st, ExamMode::violation);
        enforcer.start();
        showBanner(st);
        long ends = st.path("endsAt").asLong(0);
        if (endTimer != null) endTimer.cancel(false);
        if (ends > 0) endTimer = timers.schedule(() -> {
            try { stop("the exam time is over"); if (Elevation.taskExists()) Elevation.trigger(); } catch (Exception e) { Log.warn("timer stop: " + e.getMessage()); }
        }, Math.max(1, ends - System.currentTimeMillis()), TimeUnit.MILLISECONDS);
        timers.scheduleWithFixedDelay(ExamMode::heartbeatFile, 0, 2, TimeUnit.SECONDS);
        startFlusher();
        violation("EXAM_STARTED", "info", (resuming ? "Exam lock resumed on this PC" : "Exam lock active on this PC")
                + (ExamSystem.isApplied() ? " (system lock applied)" : " (system lock NOT applied: no admin setup, or not yet applied)"));
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("summary", "Exam mode is on" + (ends > 0 ? " until " + new Date(ends) : ""));
        out.put("examId", st.path("examId").asText());
        out.put("systemLock", ExamSystem.isApplied());
        return out;
    }

    private static void heartbeatFile() {
        try { if (state != null) Files.writeString(aliveFile(), String.valueOf(System.currentTimeMillis())); } catch (Exception ignored) { }
    }

    static synchronized Object stop(String why) throws Exception {
        String id = state == null ? "" : state.path("examId").asText();
        stopEnforcement();
        restoreHkcu();
        ExamEnforcer.showTaskbar();
        timers.schedule(ExamEnforcer::showTaskbar, 1500, TimeUnit.MILLISECONDS); // after the enforcer's last tick
        Files.deleteIfExists(stateFile());
        Files.deleteIfExists(aliveFile());
        if (endTimer != null) endTimer.cancel(false);
        SwingUtilities.invokeLater(() -> { if (banner != null) { banner.dispose(); banner = null; } });
        if (!id.isEmpty()) post(Map.of("examId", id, "type", "EXAM_ENDED", "severity", "info", "detail", "Exam lock removed: " + why, "at", System.currentTimeMillis()));
        state = null;
        return "Exam mode is off (" + why + ")";
    }

    private static void stopEnforcement() {
        if (enforcer != null) { enforcer.stop(); enforcer = null; }
    }

    // ------------------------------------------------------------------ violations

    static void violation(String type, String severity, String detail) {
        if (state == null && !type.equals("PC_RESTARTED") && !type.equals("AGENT_KILLED")) return;
        counts.merge(type, 1, Integer::sum);
        Log.info("Exam " + type + ": " + detail);
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("examId", state == null ? "" : state.path("examId").asText());
        m.put("type", type);
        m.put("severity", severity);
        m.put("detail", detail);
        m.put("at", System.currentTimeMillis());
        post(m);
    }

    private static void post(Map<String, Object> ev) {
        outbox.add(ev);
        startFlusher();
        flush();
    }

    private static synchronized void startFlusher() {
        if (flusherStarted) return;
        flusherStarted = true;
        timers.scheduleWithFixedDelay(ExamMode::flush, 3, 3, TimeUnit.SECONDS);
    }

    private static synchronized void flush() {
        AgentConfig c = cfg;
        if (c == null || !c.isPaired()) return;
        Map<String, Object> ev;
        while ((ev = outbox.peek()) != null) {
            if (!Elevation.post(c, "/api/agents/exam/event", ev)) return; // retry on the next tick (network may be down)
            outbox.poll();
        }
    }

    // ------------------------------------------------------------------ banner

    private static void showBanner(JsonNode st) {
        SwingUtilities.invokeLater(() -> {
            try {
                if (banner != null) banner.dispose();
                banner = new JWindow();
                banner.setAlwaysOnTop(true);
                banner.setFocusableWindowState(false);
                bannerText = new JLabel("", SwingConstants.CENTER);
                bannerText.setForeground(Color.WHITE);
                bannerText.setFont(bannerText.getFont().deriveFont(Font.BOLD, 13f));
                bannerText.setBorder(BorderFactory.createEmptyBorder(5, 14, 5, 14));
                banner.getContentPane().setBackground(new Color(0xB3, 0x26, 0x1E));
                banner.getContentPane().add(bannerText);
                updateBanner();
                banner.pack();
                Dimension scr = Toolkit.getDefaultToolkit().getScreenSize();
                banner.setLocation(scr.width - banner.getWidth() - 12, 6);
                banner.setVisible(true);
                new javax.swing.Timer(1000, e -> { updateBanner(); if (banner != null) banner.toFront(); }).start();
                String notice = st.path("notice").asText("");
                String msg = "This is a supervised exam. This PC is monitored: your screen is visible to the examiner and every attempt to open "
                        + "other programs, websites, new tabs, or to restart or shut down is recorded and reported."
                        + (notice.isBlank() ? "" : "\n\n" + notice);
                JOptionPane pane = new JOptionPane(msg, JOptionPane.WARNING_MESSAGE);
                JDialog d = pane.createDialog("Exam in progress - monitored");
                d.setAlwaysOnTop(true);
                d.setModal(false);
                d.setVisible(true);
            } catch (Throwable t) { Log.warn("Banner failed: " + t.getMessage()); }
        });
    }

    private static void updateBanner() {
        if (state == null || bannerText == null) return;
        long ends = state.path("endsAt").asLong(0);
        String left = "";
        if (ends > 0) {
            long s = Math.max(0, (ends - System.currentTimeMillis()) / 1000);
            left = String.format("   |   %d:%02d:%02d left", s / 3600, s / 60 % 60, s % 60);
        }
        bannerText.setText("EXAM MODE - this PC is monitored" + left);
        if (banner != null) { banner.pack(); Dimension scr = Toolkit.getDefaultToolkit().getScreenSize(); banner.setLocation(scr.width - banner.getWidth() - 12, 6); }
    }

    // ------------------------------------------------------------------ starting the allowed app

    private static void launchApps(JsonNode launch) {
        if (launch == null || !launch.isArray()) return;
        for (JsonNode l : launch) {
            try {
                List<String> parts = SoftwareOps.splitArgs(l.asText());
                if (parts.isEmpty()) continue;
                String first = parts.get(0).replace("\"", "");
                if (first.startsWith("http://") || first.startsWith("https://")) {
                    new ProcessBuilder("rundll32", "url.dll,FileProtocolHandler", first).start();
                    continue;
                }
                List<String> cmd = new ArrayList<>();
                cmd.add(resolveExe(first));
                for (int i = 1; i < parts.size(); i++) cmd.add(parts.get(i).replace("\"", ""));
                new ProcessBuilder(cmd).start();
            } catch (Exception e) { Log.warn("Could not start " + l.asText() + ": " + e.getMessage()); }
        }
    }

    /** The exe that opens https links for this user (e.g. chrome.exe), or "" if it cannot be determined. */
    static String defaultBrowserExe() {
        try {
            String progId = Advapi32Util.registryGetStringValue(WinReg.HKEY_CURRENT_USER,
                    "Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\https\\UserChoice", "ProgId");
            String cmd = Advapi32Util.registryGetStringValue(WinReg.HKEY_CLASSES_ROOT, progId + "\\shell\\open\\command", "");
            cmd = cmd.trim();
            String exe = cmd.startsWith("\"") ? cmd.substring(1, Math.max(1, cmd.indexOf('"', 1))) : cmd.split("\\s+")[0];
            int sl = Math.max(exe.lastIndexOf('\\'), exe.lastIndexOf('/'));
            exe = exe.substring(sl + 1).toLowerCase(Locale.ROOT);
            if (exe.endsWith(".exe") && !exe.equals("launchwinapp.exe")) return exe;
            if (progId.toLowerCase(Locale.ROOT).startsWith("msedge") || exe.equals("launchwinapp.exe")) return "msedge.exe";
        } catch (Throwable t) {
            Log.warn("Default browser lookup failed: " + t.getMessage());
        }
        return "msedge.exe"; // Windows' fallback handler for links
    }

    static String resolveExe(String name) {
        if (name.contains("\\") || name.contains("/")) return name;
        String n = name.toLowerCase(Locale.ROOT).endsWith(".exe") ? name : name + ".exe";
        for (WinReg.HKEY root : new WinReg.HKEY[]{WinReg.HKEY_LOCAL_MACHINE, WinReg.HKEY_CURRENT_USER}) {
            try {
                String v = Advapi32Util.registryGetStringValue(root, "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\App Paths\\" + n, "");
                if (v != null && !v.isBlank()) return v.replace("\"", "");
            } catch (Throwable ignored) { }
        }
        return n;
    }

    // ------------------------------------------------------------------ per-user Windows policies

    private static final String POL = "Software\\Microsoft\\Windows\\CurrentVersion\\Policies";
    static final List<String> DISALLOWED = List.of("powershell.exe", "pwsh.exe", "powershell_ise.exe", "wt.exe", "mmc.exe", "regedit.exe", "regedt32.exe",
            "msconfig.exe", "taskkill.exe", "wmic.exe", "control.exe", "perfmon.exe", "resmon.exe", "shutdown.exe", "compmgmt.exe", "wsl.exe", "bash.exe",
            "mstsc.exe", "msra.exe", "quickassist.exe", "snippingtool.exe", "screenclippinghost.exe");

    private static void applyHkcu(JsonNode st) throws Exception {
        if (Files.exists(backupFile())) restoreHkcu(); // keep the very first backup honest
        ObjectNode backup = JSON.createObjectNode();
        List<Object[]> set = new ArrayList<>();
        set.add(new Object[]{POL + "\\System", "DisableTaskMgr", 1});
        set.add(new Object[]{POL + "\\System", "DisableLockWorkstation", 1});
        set.add(new Object[]{POL + "\\System", "DisableChangePassword", 1});
        set.add(new Object[]{POL + "\\System", "DisableRegistryTools", 1});
        set.add(new Object[]{POL + "\\Explorer", "NoRun", 1});
        set.add(new Object[]{POL + "\\Explorer", "NoClose", 1});
        set.add(new Object[]{POL + "\\Explorer", "NoLogoff", 1});
        set.add(new Object[]{POL + "\\Explorer", "NoWinKeys", 1});
        set.add(new Object[]{POL + "\\Explorer", "NoControlPanel", 1});
        set.add(new Object[]{POL + "\\Explorer", "NoTrayContextMenu", 1});
        set.add(new Object[]{POL + "\\Explorer", "DisallowRun", 1});
        set.add(new Object[]{"Software\\Policies\\Microsoft\\Windows\\System", "DisableCMD", 2});
        Set<String> allowedExes = new HashSet<>();
        for (JsonNode n : st.path("allowedApps")) {
            String x = n.asText("").trim().toLowerCase(Locale.ROOT);
            int sl = Math.max(x.lastIndexOf('\\'), x.lastIndexOf('/'));
            if (sl >= 0) x = x.substring(sl + 1);
            if (!x.isEmpty()) allowedExes.add(x.endsWith(".exe") ? x : x + ".exe");
        }
        int i = 1;
        for (String exe : DISALLOWED) {
            if (!allowedExes.contains(exe.toLowerCase(Locale.ROOT))) {
                set.add(new Object[]{POL + "\\Explorer\\DisallowRun", String.valueOf(i++), exe});
            }
        }
        WinReg.HKEY root = WinReg.HKEY_CURRENT_USER;
        for (Object[] s : set) {
            String path = (String) s[0], name = (String) s[1];
            ObjectNode rec = backup.putObject(path + "|" + name);
            try {
                boolean had = Advapi32Util.registryKeyExists(root, path) && Advapi32Util.registryValueExists(root, path, name);
                rec.put("had", had);
                if (had) {
                    Object old = Advapi32Util.registryGetValues(root, path).get(name);
                    if (old instanceof Integer n) { rec.put("t", "d"); rec.put("v", n); } else { rec.put("t", "s"); rec.put("v", String.valueOf(old)); }
                }
                ensureKey(root, path);
                if (s[2] instanceof Integer n) Advapi32Util.registrySetIntValue(root, path, name, n);
                else Advapi32Util.registrySetStringValue(root, path, name, (String) s[2]);
            } catch (Throwable t) { Log.warn("Policy " + name + " failed: " + t.getMessage()); }
        }
        Files.writeString(backupFile(), JSON.writeValueAsString(backup));
    }

    private static void ensureKey(WinReg.HKEY root, String path) {
        String[] parts = path.split("\\\\");
        StringBuilder cur = new StringBuilder();
        for (String p : parts) {
            String parent = cur.toString();
            if (cur.length() > 0) cur.append('\\');
            cur.append(p);
            if (!Advapi32Util.registryKeyExists(root, cur.toString())) {
                if (parent.isEmpty()) Advapi32Util.registryCreateKey(root, p); else Advapi32Util.registryCreateKey(root, parent, p);
            }
        }
    }

    static void restoreHkcu() {
        try {
            if (!Files.exists(backupFile())) return;
            JsonNode backup = JSON.readTree(Files.readString(backupFile()));
            WinReg.HKEY root = WinReg.HKEY_CURRENT_USER;
            Iterator<Map.Entry<String, JsonNode>> it = backup.fields();
            while (it.hasNext()) {
                Map.Entry<String, JsonNode> e = it.next();
                String[] pn = e.getKey().split("\\|", 2);
                String path = pn[0], name = pn[1];
                if (!path.startsWith("Software\\")) continue; // the backup only ever holds the policy keys written above
                try {
                    if (e.getValue().path("had").asBoolean()) {
                        if ("d".equals(e.getValue().path("t").asText())) Advapi32Util.registrySetIntValue(root, path, name, e.getValue().path("v").asInt());
                        else Advapi32Util.registrySetStringValue(root, path, name, e.getValue().path("v").asText());
                    } else if (Advapi32Util.registryKeyExists(root, path) && Advapi32Util.registryValueExists(root, path, name)) {
                        Advapi32Util.registryDeleteValue(root, path, name);
                    }
                } catch (Throwable t) { Log.warn("Policy restore " + name + ": " + t.getMessage()); }
            }
            try { // the DisallowRun list key we created
                String k = POL + "\\Explorer\\DisallowRun";
                if (Advapi32Util.registryKeyExists(root, k) && Advapi32Util.registryGetValues(root, k).isEmpty()) Advapi32Util.registryDeleteKey(root, k);
            } catch (Throwable ignored) { }
            Files.deleteIfExists(backupFile());
        } catch (Throwable t) { Log.warn("restoreHkcu: " + t.getMessage()); }
    }
}
