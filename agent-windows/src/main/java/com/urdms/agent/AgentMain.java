package com.urdms.agent;

import java.util.Arrays;
import javax.swing.*;

/**
 * URDMS Windows agent entry point.
 *
 * Usage:
 *   java -jar urdms-agent.jar                       (pairs interactively on first run, then connects)
 *   java -jar urdms-agent.jar --pair URL CODE       (non-interactive pairing for scripted lab deployment)
 *   java -jar urdms-agent.jar --unpair              (forget server and token)
 *   java -jar urdms-agent.jar --broadcast-send URL ID   (share this screen with lab PCs; key on stdin)
 *   java -jar urdms-agent.jar --list-sources            (monitors and windows that can be shared, as JSON)
 */
public final class AgentMain {
    private AgentMain() {}

    public static void main(String[] args) throws Exception {
        try { UIManager.setLookAndFeel(UIManager.getSystemLookAndFeelClassName()); } catch (Exception ignored) { }

        if (args.length >= 3 && args[0].equals("--pair")) {
            AgentConfig c;
            try {
                c = Pairing.pair(args[1], args[2]);
            } catch (Exception e) {
                // Device mode in the console app shows this line to the user, so keep it readable.
                String why = e.getMessage() == null || e.getMessage().isBlank()
                        ? "cannot reach " + args[1]
                        : e.getMessage();
                System.err.println("Pairing failed: " + why);
                System.exit(1);
                return;
            }
            // An agent from before (another pairing, an older build, a leftover process) still holds the single
            // instance lock and the old token, so the PC would show offline. Retire it; Device mode starts a fresh one.
            stopTrayFallback();
            AgentState.clear();
            System.out.println("Paired as device " + c.deviceId + ". Config: " + AgentConfig.file());
            if (args.length < 4 || !args[3].equals("--run")) return;
        }
        if (args.length >= 1 && args[0].equals("--enroll")) {
            // --enroll [URL] [--run]: find the server on the LAN (or use URL), ask to join and wait for an admin to approve.
            // Device mode in the console app runs this and shows the printed lines.
            String url = args.length >= 2 && !args[1].startsWith("--") ? args[1] : null;
            AgentConfig c;
            try {
                System.out.println("Looking for a URDMS server...");
                c = LanEnroll.discoverAndEnroll(url, 15 * 60_000L);
            } catch (Exception e) {
                System.err.println("Enrollment failed: " + (e.getMessage() == null ? "unknown error" : e.getMessage()));
                System.exit(1);
                return;
            }
            stopTrayFallback();
            AgentState.clear();
            System.out.println("Paired as device " + c.deviceId + ". Config: " + AgentConfig.file());
            if (!args[args.length - 1].equals("--run")) return;
        }
        if (args.length >= 1 && args[0].equals("--list-sources")) {
            // Run by the console app to offer "share a screen or one window" (see ShareSources).
            BroadcastSender.listSources();
            System.exit(0);
        }
        if (args.length >= 3 && args[0].equals("--broadcast-send")) {
            // Run by the console app when an admin shares their screen with the lab (see BroadcastSender).
            BroadcastSender.main(args);
            return;
        }
        if (args.length >= 2 && args[0].equals("--discover")) {
            String s = LanEnroll.findServer(Integer.parseInt(args[1]));
            if (s == null) { System.exit(1); return; }
            System.out.println(s);
            return;
        }
        if (args.length >= 2 && args[0].equals("--uninstall-protected")) {
            int rc = AppLockGuard.runInteractiveProtectedUninstall(args[1]);
            System.exit(rc);
            return;
        }

        if (args.length >= 1 && args[0].equals("--tamper-status")) {
            boolean prot = TamperGuard.isProtectedEffective(AgentConfig.load());
            System.out.println("protected=" + prot);
            System.exit(prot ? 10 : 0);
            return;
        }

        if (args.length >= 1 && args[0].equals("--verify-password")) {
            char[] pwd = readPasswordArgOrStdin(args);
            TamperGuard.VerifyResult vr = TamperGuard.verify(AgentConfig.load(), pwd);
            System.out.println(vr.message());
            System.exit(vr.ok() ? 0 : (vr.status() == TamperGuard.VerifyStatus.RATE_LIMITED ? 2 : 1));
            return;
        }

        if (args.length >= 2 && args[0].equals("--control")) {
            String action = args[1].trim();
            char[] pwd = readPasswordArgOrStdin(args);
            boolean strict = Arrays.asList(args).contains("--require-password");
            handleLocalControl(action, pwd, strict);
            return;
        }

        if (args.length >= 1 && args[0].equals("--watchdog")) {
            try {
                if (args.length >= 2 && (args[1].equals("on") || args[1].equals("off"))) {
                    System.out.println(WatchdogService.setup(args[1].equals("on")));
                }
            } catch (Exception e) {
                System.err.println("Watchdog setup failed: " + e.getMessage());
                System.exit(1);
            }
            System.out.println(WatchdogService.describe());
            return;
        }

        if (args.length >= 1 && args[0].equals("--unpair")) {
            AgentConfig c = AgentConfig.load();
            if (TamperGuard.isProtectedEffective(c)) {
                char[] pwd = readPasswordArgOrStdin(args);
                String wRes = WatchdogService.sendControl("UNPAIR", pwd);
                if (wRes != null) {
                    if (!wRes.startsWith("OK")) {
                        System.err.println(wRes);
                        System.exit(1);
                    }
                    System.out.println("Unpaired.");
                    return;
                }
                TamperGuard.VerifyResult vr = TamperGuard.verify(c, pwd);
                if (!vr.ok()) {
                    System.err.println(vr.message());
                    System.exit(1);
                }
            }
            if (WatchdogService.taskExists() && Autostart.isAdmin()) {
                try { WatchdogService.setup(false); } catch (Exception ignored) { }
            }
            java.nio.file.Files.deleteIfExists(AgentConfig.file());
            AgentState.clear();
            System.out.println("Removed " + AgentConfig.file());
            return;
        }

        if (args.length >= 1 && args[0].equals("--elevation")) {
            // --elevation on|off registers/removes the SYSTEM task for unattended installs and exam mode (run as Administrator).
            try {
                if (args.length >= 2 && (args[1].equals("on") || args[1].equals("off"))) System.out.println(Elevation.setup(args[1].equals("on")));
            } catch (Exception e) {
                System.err.println("Elevation setup failed: " + e.getMessage());
                System.exit(1);
            }
            System.out.println(Elevation.describe());
            return;
        }

        if (args.length >= 1 && args[0].equals("--autostart")) {
            // --autostart on|off sets it and applies it now; with no value it just reports.
            AgentConfig c = AgentConfig.load();
            if (args.length >= 2 && (args[1].equals("on") || args[1].equals("off"))) {
                boolean enable = args[1].equals("on");
                if (!enable && TamperGuard.isProtectedEffective(c)) {
                    char[] pwd = readPasswordArgOrStdin(args);
                    String wRes = WatchdogService.sendControl("AUTOSTART_OFF", pwd);
                    if (wRes != null) {
                        if (!wRes.startsWith("OK")) {
                            System.err.println(wRes);
                            System.exit(1);
                        }
                        System.out.println(Autostart.describe());
                        return;
                    }
                    TamperGuard.VerifyResult vr = TamperGuard.verify(c, pwd);
                    if (!vr.ok()) {
                        System.err.println(vr.message());
                        System.exit(1);
                    }
                }
                c.autoStart = enable;
                if (c.isPaired()) c.save();
                Autostart.apply(c.autoStart);
            }
            System.out.println(Autostart.describe());
            return;
        }

        try { java.nio.file.Files.createDirectories(java.nio.file.Path.of(Autostart.tmpDir())); } catch (Exception ignored) { }

        AgentConfig cfg = AgentConfig.load();
        if (!cfg.isPaired()) {
            // An unpaired PC has nothing to start at logon (pairing turns it back on). A logon entry left behind by
            // a removed pairing would otherwise pop the pairing dialog at every logon, so drop it, and when this is
            // that logon start, exit without asking.
            Autostart.apply(false);
            if (java.util.Arrays.asList(args).contains(Autostart.LOGON_ARG)) {
                System.out.println("Not paired - started at logon, nothing to do; auto-start removed.");
                System.exit(0);
                return;
            }
            cfg = Pairing.dialog();
            if (cfg == null) {
                System.out.println("Not paired - exiting.");
                System.exit(1);
            }
        }

        // Auto-start at logon and Device mode in the console can both launch the agent: keep one.
        if (!holdInstanceLock()) {
            // A healthy agent keeps the PC; a leftover one (old pairing, rejected, no state file) must not block
            // the new pairing, otherwise the PC stays offline although it is paired.
            if (incumbentHealthy()) {
                Log.info("Another URDMS agent is already running on this PC - exiting.");
                System.exit(0); // the tray/Swing threads would otherwise keep this idle JVM alive for ever
                return;
            }
            Log.warn("A stale agent holds this PC - replacing it");
            stopTrayFallback();
            AgentState.clear();
            Thread.sleep(1500);
            if (!holdInstanceLock()) {
                Log.warn("Could not replace the other agent - exiting.");
                System.exit(0);
                return;
            }
        }
        if (TamperGuard.isProtectedLocal()) {
            TamperGuard.hardenCurrentProcess();
        }
        if (Autostart.isAdmin()) {
            TamperGuard.backupAgentConfig(cfg);
        }
        ProtectedApps.init();
        AppSelfUpdate.warmUp();
        AppSelfUpdate.start(cfg);
        boolean autoStart = cfg.autoStart;
        Thread.ofPlatform().daemon().name("urdms-autostart").start(() -> Autostart.apply(autoStart));

        Log.info("URDMS agent " + ServerConnection.VERSION + " on " + SystemInfo.hostname() + " -> " + cfg.serverUrl);
        ServerConnection conn = new ServerConnection(cfg);
        AgentConfig finalCfg = cfg;
        SwingUtilities.invokeAndWait(() -> new TrayUi(conn, finalCfg).install());
        AgentState.publish(conn);
        conn.start();
        Thread.ofPlatform().daemon().name("urdms-webrtc-warmup").start(RemoteSession::prewarm);
        Thread.currentThread().join();
    }

    /** The agent that holds the instance lock is alive and in a working state (per its state file). */
    private static boolean incumbentHealthy() {
        try {
            java.util.Properties p = new java.util.Properties();
            try (java.io.Reader r = java.nio.file.Files.newBufferedReader(AgentState.file())) { p.load(r); }
            long pid = Long.parseLong(p.getProperty("pid", "0").trim());
            String st = p.getProperty("state", "");
            boolean alive = ProcessHandle.of(pid).map(ProcessHandle::isAlive).orElse(false);
            return alive && !st.equals("rejected");
        } catch (Exception e) {
            return false; // no readable state file: not a healthy, current agent
        }
    }

    /** Held until this JVM exits (kept in a static so it is never garbage-collected and released). */
    private static java.nio.channels.FileLock instanceLock;

    private static boolean holdInstanceLock() {
        try {
            java.nio.file.Path f = AgentConfig.file().resolveSibling("agent.lock");
            java.nio.file.Files.createDirectories(f.getParent());
            java.nio.channels.FileChannel ch = java.nio.channels.FileChannel.open(f,
                    java.nio.file.StandardOpenOption.CREATE, java.nio.file.StandardOpenOption.WRITE);
            instanceLock = ch.tryLock();
            if (instanceLock == null) ch.close();
            return instanceLock != null;
        } catch (java.nio.channels.OverlappingFileLockException e) {
            return false;
        } catch (Exception e) {
            return true; // cannot lock (odd file system): better two agents than none
        }
    }

    private static char[] readPasswordArgOrStdin(String[] args) throws Exception {
        for (String a : args) {
            if ("--password-stdin".equals(a)) return TamperGuard.readPasswordFromStdin();
        }
        if (System.console() != null) return System.console().readPassword("Admin uninstall password: ");
        return TamperGuard.readPasswordFromStdin();
    }

    private static void handleLocalControl(String action, char[] pwd, boolean strict) {
        try {
            String wRes = WatchdogService.sendControl(action, pwd, strict);
            if (wRes != null) {
                if (wRes.startsWith("OK")) {
                    System.out.println("OK");
                    return;
                }
                System.err.println(wRes.replaceFirst("^[A-Z_]+:", ""));
                System.exit(wRes.startsWith("RATE_LIMITED") ? 2 : 1);
                return;
            }
            AgentConfig cfg = AgentConfig.load();
            if (strict || TamperGuard.isProtectedEffective(cfg)) {
                TamperGuard.VerifyResult vr = TamperGuard.verify(cfg, pwd, strict);
                if (!vr.ok()) {
                    System.err.println(vr.message());
                    System.exit(vr.status() == TamperGuard.VerifyStatus.RATE_LIMITED ? 2 : 1);
                    return;
                }
            }
            switch (action) {
                case "STOP_AGENT" -> {
                    stopTrayFallback();
                    AgentState.clear();
                    System.out.println("OK");
                }
                case "AUTOSTART_OFF" -> {
                    cfg.autoStart = false;
                    if (cfg.isPaired()) cfg.save();
                    Autostart.apply(false);
                    stopTrayFallback();
                    AgentState.clear();
                    System.out.println("OK");
                }
                case "UNPAIR" -> {
                    stopTrayFallback();
                    AgentState.clear();
                    Autostart.apply(false);
                    java.nio.file.Files.deleteIfExists(AgentConfig.file());
                    System.out.println("OK");
                }
                default -> {
                    System.err.println("Unknown control action: " + action);
                    System.exit(1);
                }
            }
        } catch (Exception e) {
            System.err.println(e.getMessage() == null ? e.toString() : e.getMessage());
            System.exit(1);
        } finally {
            java.util.Arrays.fill(pwd, '\0');
        }
    }

    /**
     * ProcessHandle often cannot read the command line of a process started in another session or by the
     * task scheduler, so look the agents up through WMI as well and end them with taskkill.
     */
    private static void stopOtherAgentsByWmi() {
        try {
            String self = String.valueOf(ProcessHandle.current().pid());
            String ps = "Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*urdms-agent.jar*'"
                    + " -and $_.CommandLine -notmatch '--control|WatchdogService|--pair|--unpair' -and $_.ProcessId -ne " + self
                    + " } | ForEach-Object { taskkill /F /PID $_.ProcessId | Out-Null }";
            Process p = new ProcessBuilder("powershell", "-NoProfile", "-NonInteractive", "-Command", ps)
                    .redirectErrorStream(true).start();
            p.getInputStream().readAllBytes();
            p.waitFor(15, java.util.concurrent.TimeUnit.SECONDS);
        } catch (Exception e) {
            Log.warn("WMI agent lookup failed: " + e.getMessage());
        }
    }

    private static void stopTrayFallback() {
        stopOtherAgentsByWmi();
        long self = ProcessHandle.current().pid();
        ProcessHandle.allProcesses().forEach(ph -> {
            if (ph.pid() == self) return;
            String line = ph.info().commandLine().orElse("").toLowerCase(java.util.Locale.ROOT);
            if (line.contains("urdms-agent.jar") && !line.contains("--control") && !line.contains("watchdogservice")) {
                ph.destroyForcibly();
                try { ph.onExit().get(5, java.util.concurrent.TimeUnit.SECONDS); } catch (Exception ignored) { }
            }
        });
    }
}
