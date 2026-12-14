package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.io.PrintWriter;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.security.MessageDigest;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Persistent NT AUTHORITY\SYSTEM watchdog ("URDMS Watchdog").
 *
 * Responsibilities:
 * 1. Auto-respawns the tray agent in the active user desktop session via the "URDMS Agent" logon task
 *    whenever a user terminates or crashes it (unless explicitly paused by an admin password).
 * 2. Hardens the running tray agent process DACL & Owner to SYSTEM so standard users cannot use
 *    Task Manager "End Task" or taskkill.
 * 3. Protects and restores agent.properties & scheduled tasks, and performs privileged JAR updates
 *    directly from the paired Core Server when Program Files\URDMS\agent is read-only to students.
 * 4. Exposes a localhost loopback control port so Device Mode / uninstaller actions verify the
 *    per-PC admin password with SYSTEM before stopping, disabling autostart, or unpairing.
 */
public final class WatchdogService {
    public static final String TASK = "URDMS Watchdog";
    private static final ObjectMapper JSON = new ObjectMapper();
    private static final int MAX_LOCAL_FAILS = 5;
    private static final long LOCKOUT_MS = 60_000L;

    private static volatile boolean pausedByAdmin;
    private static volatile boolean running = true;
    private static final AtomicBoolean syncNow = new AtomicBoolean(true);
    private static final AtomicBoolean updateNow = new AtomicBoolean(false);
    private static FileLock daemonLock;

    private WatchdogService() {}

    public static void main(String[] args) {
        if (args.length > 0 && "--daemon".equals(args[0])) {
            runDaemon();
            return;
        }
        System.err.println("Usage: WatchdogService --daemon");
    }

    public static boolean taskExists() {
        try {
            Process p = new ProcessBuilder("schtasks", "/Query", "/TN", TASK).redirectErrorStream(true).start();
            p.getInputStream().readAllBytes();
            return p.waitFor(15, TimeUnit.SECONDS) && p.exitValue() == 0;
        } catch (Exception e) {
            return false;
        }
    }

    public static String describe() {
        if (taskExists()) return "Tamper watchdog: active (scheduled task \"" + TASK + "\" runs as SYSTEM at boot).";
        return "Tamper watchdog: NOT installed. Run setup/install-autostart as Administrator.";
    }

    /** Registers or removes "URDMS Watchdog" (requires Administrator / SYSTEM). */
    public static String setup(boolean on) throws Exception {
        if (!Autostart.isAdmin() && !Elevation.isElevated()) {
            throw new IllegalStateException("Watchdog setup requires Administrator rights.");
        }
        if (!on) {
            try { run(20, "schtasks", "/End", "/TN", TASK); } catch (Exception ignored) { }
            try { run(20, "schtasks", "/Delete", "/F", "/TN", TASK); } catch (Exception ignored) { }
            stopDaemonProcesses();
            Autostart.apply(false);
            AgentState.clear();
            AppLockGuard.restoreAllForUninstall();
            TamperGuard.clearForUninstall();
            return "Watchdog task and tamper vault removed.";
        }

        Path jar = AgentUpdater.selfJar();
        if (jar == null) throw new IllegalStateException("Cannot locate urdms-agent.jar");
        AgentConfig cfg = AgentConfig.load();
        if (cfg.isPaired()) TamperGuard.backupAgentConfig(cfg);
        TamperGuard.lockVaultAcl();

        String javaw = javawPath();
        String arguments = "--enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir=\"" + Autostart.tmpDir()
                + "\" -cp \"" + jar + "\" com.urdms.agent.WatchdogService --daemon";

        String xml = """
                <?xml version="1.0" encoding="UTF-16"?>
                <Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
                  <RegistrationInfo><Description>URDMS SYSTEM tamper-protection watchdog. Keeps the URDMS lab agent running and protects configuration.</Description></RegistrationInfo>
                  <Triggers>
                    <BootTrigger><Enabled>true</Enabled><Delay>PT5S</Delay></BootTrigger>
                  </Triggers>
                  <Principals><Principal id="S"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
                  <Settings>
                    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
                    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
                    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
                    <AllowHardTerminate>false</AllowHardTerminate>
                    <StartWhenAvailable>true</StartWhenAvailable>
                    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
                    <AllowStartOnDemand>true</AllowStartOnDemand>
                    <Enabled>true</Enabled>
                    <Hidden>true</Hidden>
                    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
                    <Priority>4</Priority>
                    <RestartOnFailure><Interval>PT1M</Interval><Count>999</Count></RestartOnFailure>
                  </Settings>
                  <Actions Context="S"><Exec><Command>%s</Command><Arguments>%s</Arguments><WorkingDirectory>%s</WorkingDirectory></Exec></Actions>
                </Task>
                """.formatted(esc(javaw), esc(arguments), esc(jar.getParent().toString()));

        Path tmpXml = Files.createTempFile("urdms-watchdog", ".xml");
        try {
            Files.writeString(tmpXml, xml, StandardCharsets.UTF_16);
            if (run(30, "schtasks", "/Create", "/F", "/TN", TASK, "/XML", tmpXml.toString()) == null) {
                throw new IllegalStateException("schtasks /Create failed for " + TASK);
            }
        } finally {
            Files.deleteIfExists(tmpXml);
        }

        // Only SYSTEM and Builtin Administrators may view, run, stop, or delete URDMS Watchdog.
        String ps = "$s=New-Object -ComObject Schedule.Service;$s.Connect();$t=$s.GetFolder('\\').GetTask('" + TASK
                + "');$t.SetSecurityDescriptor('D:(A;;FA;;;SY)(A;;FA;;;BA)',0)";
        if (run(20, "powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps) == null) {
            throw new IllegalStateException("Failed to restrict ACL on " + TASK);
        }

        run(15, "schtasks", "/Run", "/TN", TASK);
        return "URDMS Watchdog scheduled task registered and started as SYSTEM.";
    }

    /** Triggers async tamper-config sync on the local SYSTEM watchdog (unprivileged safe ping). */
    public static void triggerSync() {
        Thread.ofPlatform().daemon().name("watchdog-sync").start(() -> sendControl("SYNC", null));
    }

    /** Triggers async self-update check on the local SYSTEM watchdog. */
    public static boolean triggerSelfUpdate() {
        String r = sendControl("UPDATE", null);
        return r != null && r.startsWith("OK");
    }

    /**
     * Sends an admin-password-authenticated control command (STOP_AGENT, AUTOSTART_OFF, UNPAIR)
     * to the local SYSTEM watchdog. Returns null when the watchdog daemon is not running.
     */
    public static final String STRICT_PREFIX = "STRICT|";

    public static String sendControl(String action, char[] password) {
        return sendControl(action, password, false);
    }

    /** With {@code strict}, the watchdog refuses when no uninstall password is set (client accounts). */
    public static String sendControl(String action, char[] password, boolean strict) {
        if (strict) action = STRICT_PREFIX + action;
        Path portFile = TamperGuard.watchdogPortFile();
        if (!Files.exists(portFile)) return null;
        int port;
        try {
            port = Integer.parseInt(Files.readString(portFile, StandardCharsets.UTF_8).trim());
        } catch (Exception e) {
            return null;
        }
        String b64Pwd = password == null ? ""
                : Base64.getEncoder().encodeToString(new String(password).getBytes(StandardCharsets.UTF_8));
        try (Socket s = new Socket(InetAddress.getLoopbackAddress(), port)) {
            s.setSoTimeout(10_000);
            PrintWriter out = new PrintWriter(new OutputStreamWriter(s.getOutputStream(), StandardCharsets.UTF_8), true);
            BufferedReader in = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.UTF_8));
            out.println(action);
            if (!b64Pwd.isEmpty()) out.println(b64Pwd);
            else out.println("");
            return in.readLine();
        } catch (Exception e) {
            return null;
        }
    }

    // ------------------------------------------------------------------ daemon

    private static void runDaemon() {
        if (!holdDaemonLock()) {
            Log.info("Watchdog daemon already running - exiting.");
            return;
        }
        TamperGuard.enablePrivilege("SeDebugPrivilege");
        TamperGuard.enablePrivilege("SeTakeOwnershipPrivilege");
        TamperGuard.enablePrivilege("SeRestorePrivilege");
        TamperGuard.hardenCurrentProcess();
        TamperGuard.restoreAgentConfigIfMissing();
        TamperGuard.lockVaultAcl();

        ServerSocket srv = startControlServer();
        if (srv != null) {
            Thread.ofPlatform().daemon().name("watchdog-ipc").start(() -> acceptLoop(srv));
        }

        Set<Long> hardenedPids = new HashSet<>();
        Set<Long> seenProcPids = new HashSet<>();
        ProcessHandle.allProcesses().forEach(ph -> seenProcPids.add(ph.pid()));
        long lastSpawnAt = 0;
        long lastSyncAt = 0;
        long lastUpdateCheckAt = 0;
        long lastHousekeepingAt = 0;

        while (running) {
            boolean appsLocked = AppLockGuard.hasLockedApps();
            try {
                long now = System.currentTimeMillis();
                if (appsLocked) {
                    Set<Long> curPids = new HashSet<>();
                    List<ProcessHandle> freshPids = new ArrayList<>();
                    ProcessHandle.allProcesses().forEach(ph -> {
                        curPids.add(ph.pid());
                        if (!seenProcPids.contains(ph.pid())) freshPids.add(ph);
                    });
                    seenProcPids.retainAll(curPids);
                    seenProcPids.addAll(curPids);
                    for (ProcessHandle ph : freshPids) {
                        AppLockGuard.inspectProcessAsSystem(ph);
                    }
                }

                if (syncNow.getAndSet(false) || now - lastSyncAt > 30_000L) {
                    lastSyncAt = now;
                    AgentConfig cfg = AgentConfig.load();
                    syncFromServer(cfg);
                    AppLockGuard.reconcileLocks();
                }

                if (now - lastHousekeepingAt >= 2_000L) {
                    lastHousekeepingAt = now;
                    TamperGuard.restoreAgentConfigIfMissing();
                    AgentConfig cfg = AgentConfig.load();

                    if (updateNow.getAndSet(false) || (now - lastUpdateCheckAt > 120_000L && cfg.isPaired())) {
                        lastUpdateCheckAt = now;
                        if (applyUpdateIfBehind(cfg)) return; // swapped via helper; JVM halted
                    }

                    Set<Long> trayPids = findTrayAgentPids();
                    hardenedPids.retainAll(trayPids);

                    if (TamperGuard.isProtectedLocal()) {
                        for (Long pid : trayPids) {
                            if (hardenedPids.add(pid)) {
                                TamperGuard.hardenProcessPid(pid, true);
                            }
                        }
                    }

                    if (!pausedByAdmin && trayPids.isEmpty() && cfg.isPaired() && cfg.autoStart
                            && isInteractiveUserPresent() && now - lastSpawnAt > 4_000L) {
                        lastSpawnAt = now;
                        Log.info("Watchdog: tray agent missing in active session - respawning via " + Autostart.TASK);
                        Autostart.apply(true);
                        Autostart.lockScheduledTaskAcl();
                        run(15, "schtasks", "/Run", "/TN", Autostart.TASK);
                    }
                }
            } catch (Throwable t) {
                Log.warn("Watchdog loop error: " + t.getMessage());
            }

            try {
                Thread.sleep(appsLocked ? 400 : 2000);
            } catch (InterruptedException e) {
                return;
            }
        }
    }

    private static boolean holdDaemonLock() {
        try {
            Files.createDirectories(TamperGuard.vaultDir());
            Path f = TamperGuard.vaultDir().resolve("watchdog.lock");
            FileChannel ch = FileChannel.open(f, StandardOpenOption.CREATE, StandardOpenOption.WRITE);
            daemonLock = ch.tryLock();
            if (daemonLock == null) ch.close();
            return daemonLock != null;
        } catch (Exception e) {
            return true;
        }
    }

    private static ServerSocket startControlServer() {
        try {
            ServerSocket srv = new ServerSocket(0, 16, InetAddress.getLoopbackAddress());
            Files.createDirectories(TamperGuard.vaultDir());
            Files.writeString(TamperGuard.watchdogPortFile(), String.valueOf(srv.getLocalPort()), StandardCharsets.UTF_8);
            TamperGuard.lockVaultAcl();
            return srv;
        } catch (Exception e) {
            Log.warn("Watchdog control server failed: " + e.getMessage());
            return null;
        }
    }

    private static void acceptLoop(ServerSocket srv) {
        int failed = 0;
        long lockedUntil = 0;
        while (running) {
            try (Socket s = srv.accept()) {
                s.setSoTimeout(5000);
                BufferedReader in = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.UTF_8));
                PrintWriter out = new PrintWriter(new OutputStreamWriter(s.getOutputStream(), StandardCharsets.UTF_8), true);
                String action = in.readLine();
                String b64Pwd = in.readLine();
                if (action == null) continue;
                switch (action.trim()) {
                    case "PING" -> out.println("OK");
                    case "SYNC" -> {
                        syncNow.set(true);
                        out.println("OK");
                    }
                    case "UPDATE" -> {
                        updateNow.set(true);
                        out.println("OK");
                    }
                    case "REVOKED_UNPAIR" -> {
                        // The admin removed this device. No password: the server itself must confirm it.
                        AgentConfig cfg = AgentConfig.load();
                        if (cfg.isPaired() && serverSaysRevoked(cfg)) {
                            executeAuthorizedControl("UNPAIR", cfg);
                            out.println("OK");
                        } else {
                            out.println("DENIED:Server has not revoked this device");
                        }
                    }
                    case "RESYNC_LOCKS" -> {
                        AppLockGuard.reconcileLocks();
                        syncNow.set(true);
                        out.println("OK");
                    }
                    default -> {
                        String act = action.trim();
                        boolean strict = act.startsWith(STRICT_PREFIX);
                        if (strict) act = act.substring(STRICT_PREFIX.length());
                        boolean isUnlockApp = act.startsWith("UNINSTALL_PREP:");
                        boolean isKnown = isUnlockApp || "STOP_AGENT".equals(act)
                                || "AUTOSTART_OFF".equals(act) || "UNPAIR".equals(act);
                        if (!isKnown) {
                            out.println("ERROR:Unknown command");
                            continue;
                        }
                        long now = System.currentTimeMillis();
                        if (now < lockedUntil) {
                            out.println("RATE_LIMITED:Too many wrong attempts. Wait 60 seconds.");
                            continue;
                        }
                        char[] pwd = decodeBase64Chars(b64Pwd);
                        try {
                            AgentConfig cfg = AgentConfig.load();
                            TamperGuard.VerifyResult vr = TamperGuard.verify(cfg, pwd, strict);
                            if (!vr.ok()) {
                                if (vr.status() == TamperGuard.VerifyStatus.RATE_LIMITED) {
                                    lockedUntil = now + LOCKOUT_MS;
                                    out.println("RATE_LIMITED:" + vr.message());
                                } else {
                                    failed++;
                                    if (failed >= MAX_LOCAL_FAILS) {
                                        lockedUntil = now + LOCKOUT_MS;
                                        failed = 0;
                                    }
                                    out.println("DENIED:" + vr.message());
                                }
                                continue;
                            }
                            failed = 0;
                            lockedUntil = 0;
                            if (isUnlockApp) {
                                String key = new String(Base64.getDecoder().decode(act.substring("UNINSTALL_PREP:".length())), StandardCharsets.UTF_8);
                                String orig = AppLockGuard.prepareAuthorizedUninstall(key);
                                if (orig == null || orig.isBlank()) {
                                    out.println("ERROR:Protected app state not found");
                                } else {
                                    out.println("OK:" + Base64.getEncoder().encodeToString(orig.getBytes(StandardCharsets.UTF_8)));
                                }
                            } else {
                                executeAuthorizedControl(act, cfg);
                                out.println("OK");
                            }
                        } finally {
                            Arrays.fill(pwd, '\0');
                        }
                    }
                }
            } catch (Exception ignored) { }
        }
    }

    private static void executeAuthorizedControl(String action, AgentConfig cfg) {
        pausedByAdmin = true;
        switch (action) {
            case "STOP_AGENT" -> {
                stopTrayAgentProcesses();
                AgentState.clear();
            }
            case "AUTOSTART_OFF" -> {
                cfg.autoStart = false;
                try {
                    TamperGuard.restoreUserWritableAcl(AgentConfig.file());
                    if (cfg.isPaired()) {
                        cfg.save();
                        TamperGuard.backupAgentConfig(cfg);
                    }
                    if (TamperGuard.isProtectedLocal()) TamperGuard.lockFileReadOnlyForUsers(AgentConfig.file());
                } catch (Exception e) {
                    Log.warn("Failed updating autoStart=false: " + e.getMessage());
                }
                Autostart.apply(false);
                stopTrayAgentProcesses();
                AgentState.clear();
            }
            case "UNPAIR" -> {
                stopTrayAgentProcesses();
                AgentState.clear();
                Autostart.apply(false);
                AppLockGuard.restoreAllForUninstall();
                try { Files.deleteIfExists(AgentConfig.file()); } catch (Exception ignored) { }
                TamperGuard.clearForUninstall();
                running = false;
                try { run(15, "schtasks", "/Delete", "/F", "/TN", Elevation.TASK); } catch (Exception ignored) { }
                try { run(15, "schtasks", "/Delete", "/F", "/TN", TASK); } catch (Exception ignored) { }
                Thread.ofPlatform().daemon().start(() -> {
                    try { Thread.sleep(400); } catch (InterruptedException ignored) { }
                    System.exit(0);
                });
            }
            default -> { }
        }
    }

    /** True only when the server answers 401 to this device's token, i.e. an admin removed the device. */
    static boolean serverSaysRevoked(AgentConfig cfg) {
        try {
            String base = cfg.serverUrl.trim().replaceAll("/+$", "");
            HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(5)).build();
            HttpResponse<String> res = http.send(HttpRequest.newBuilder(URI.create(base + "/api/agents/tamper-config"))
                    .timeout(Duration.ofSeconds(8))
                    .header("Authorization", "Bearer " + cfg.token)
                    .GET().build(), HttpResponse.BodyHandlers.ofString());
            return res.statusCode() == 401;
        } catch (Exception e) {
            return false;
        }
    }

    private static void syncFromServer(AgentConfig cfg) {
        if (cfg == null || !cfg.isPaired()) return;
        try {
            String base = cfg.serverUrl.trim().replaceAll("/+$", "");
            HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(4)).build();
            HttpResponse<String> res = http.send(HttpRequest.newBuilder(URI.create(base + "/api/agents/tamper-config"))
                    .timeout(Duration.ofSeconds(6))
                    .header("Authorization", "Bearer " + cfg.token)
                    .GET().build(), HttpResponse.BodyHandlers.ofString());
            if (res.statusCode() == 401) {
                // Backstop for the agent's own immediate unpair: the admin removed this device.
                Log.warn("Server no longer knows this device - unpairing");
                executeAuthorizedControl("UNPAIR", cfg);
                return;
            }
            if (res.statusCode() == 200) {
                JsonNode j = JSON.readTree(res.body());
                boolean prot = j.path("tamperProtected").asBoolean(false);
                String hash = j.path("uninstallHash").asText("");
                TamperGuard.saveConfig(cfg, prot, hash);
                if (j.has("protectedApps")) {
                    AppLockGuard.syncFromServer(j.path("protectedApps"));
                }
            }
        } catch (Exception ignored) { }
    }

    /** Downloads verified update from server as SYSTEM and runs a detached swap + watchdog restart. */
    private static boolean applyUpdateIfBehind(AgentConfig cfg) {
        try {
            Path jar = AgentUpdater.selfJar();
            if (jar == null) return false;
            String base = cfg.serverUrl.trim().replaceAll("/+$", "");
            HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(5)).build();
            HttpResponse<String> meta = http.send(HttpRequest.newBuilder(URI.create(base + "/api/agents/release"))
                    .timeout(Duration.ofSeconds(8))
                    .header("Authorization", "Bearer " + cfg.token)
                    .GET().build(), HttpResponse.BodyHandlers.ofString());
            if (meta.statusCode() != 200) return false;
            JsonNode j = JSON.readTree(meta.body());
            String wantSha = j.path("sha256").asText("");
            if (wantSha.isBlank() || wantSha.equalsIgnoreCase(AgentUpdater.selfHash())) return false;

            Path next = TamperGuard.vaultDir().resolve("urdms-agent.jar.new");
            HttpResponse<InputStream> dl = http.send(
                    HttpRequest.newBuilder(URI.create(base + "/api/agents/release/jar?token=" + Elevation.enc(cfg.token)))
                            .timeout(Duration.ofSeconds(60)).GET().build(),
                    HttpResponse.BodyHandlers.ofInputStream());
            if (dl.statusCode() != 200) return false;
            try (InputStream in = dl.body()) { Files.copy(in, next, java.nio.file.StandardCopyOption.REPLACE_EXISTING); }

            String gotSha = sha256(next);
            if (!gotSha.equalsIgnoreCase(wantSha)) {
                Files.deleteIfExists(next);
                return false;
            }

            long selfPid = ProcessHandle.current().pid();
            stopTrayAgentProcesses();
            Path backup = TamperGuard.vaultDir().resolve("urdms-agent.jar.bak");
            Path script = TamperGuard.vaultDir().resolve("urdms-sys-update.cmd");
            String cmd = """
                    @echo off
                    set N=0
                    :wait
                    tasklist /FI "PID eq %1" /NH | find "%1" >nul || goto swap
                    set /a N+=1
                    if %N% GTR 60 goto giveup
                    ping -n 2 127.0.0.1 >nul
                    goto wait
                    :swap
                    copy /y "%~2" "%~3" >nul
                    set T=0
                    :again
                    move /y "%~4" "%~2" >nul && goto run
                    set /a T+=1
                    if %T% GTR 15 goto restore
                    ping -n 3 127.0.0.1 >nul
                    goto again
                    :restore
                    copy /y "%~3" "%~2" >nul
                    :run
                    schtasks /Run /TN "URDMS Watchdog" >nul 2>&1
                    del "%~3" >nul 2>&1
                    goto done
                    :giveup
                    del "%~4" >nul 2>&1
                    :done
                    del "%~f0" >nul 2>&1
                    """;
            Files.writeString(script, cmd, StandardCharsets.UTF_8);
            new ProcessBuilder("cmd.exe", "/c", "start", "", "/min", script.toString(),
                    String.valueOf(selfPid), jar.toString(), backup.toString(), next.toString())
                    .directory(TamperGuard.vaultDir().toFile())
                    .start();
            Thread.sleep(1000);
            AgentState.clear();
            Runtime.getRuntime().halt(0);
            return true;
        } catch (Exception e) {
            Log.warn("Watchdog self-update failed: " + e.getMessage());
            return false;
        }
    }

    private static Set<Long> findTrayAgentPids() {
        Set<Long> pids = new HashSet<>();
        long self = ProcessHandle.current().pid();
        ProcessHandle.allProcesses().forEach(ph -> {
            if (ph.pid() == self) return;
            String cmd = ph.info().command().orElse("").toLowerCase(Locale.ROOT);
            if (!cmd.endsWith("java.exe") && !cmd.endsWith("javaw.exe")) return;
            String line = ph.info().commandLine().orElse("").toLowerCase(Locale.ROOT);
            if (!line.contains("urdms-agent.jar")) return;
            if (line.contains("watchdogservice") || line.contains("elevatedrunner")
                    || line.contains("--tamper-status") || line.contains("--verify-password")
                    || line.contains("--control")) return;
            pids.add(ph.pid());
        });
        return pids;
    }

    private static boolean isInteractiveUserPresent() {
        return ProcessHandle.allProcesses().anyMatch(ph -> {
            String cmd = ph.info().command().orElse("").toLowerCase(Locale.ROOT);
            return cmd.endsWith("\\explorer.exe") || cmd.equals("explorer.exe");
        });
    }

    private static void stopTrayAgentProcesses() {
        for (Long pid : findTrayAgentPids()) {
            ProcessHandle.of(pid).ifPresent(ph -> {
                ph.destroyForcibly();
                try { ph.onExit().get(5, TimeUnit.SECONDS); } catch (Exception ignored) { }
            });
        }
    }

    private static void stopDaemonProcesses() {
        long self = ProcessHandle.current().pid();
        ProcessHandle.allProcesses().forEach(ph -> {
            if (ph.pid() == self) return;
            String line = ph.info().commandLine().orElse("").toLowerCase(Locale.ROOT);
            if (line.contains("urdms-agent.jar") && line.contains("watchdogservice")) {
                ph.destroyForcibly();
                try { ph.onExit().get(5, TimeUnit.SECONDS); } catch (Exception ignored) { }
            }
        });
    }

    private static String javawPath() {
        String cmd = ProcessHandle.current().info().command().orElse("javaw.exe");
        Path p = Path.of(cmd);
        Path w = p.resolveSibling("javaw.exe");
        return Files.isRegularFile(w) ? w.toString() : p.toString();
    }

    private static char[] decodeBase64Chars(String b64) {
        if (b64 == null || b64.isEmpty()) return new char[0];
        byte[] decoded = Base64.getDecoder().decode(b64.trim());
        try {
            return new String(decoded, StandardCharsets.UTF_8).toCharArray();
        } finally {
            Arrays.fill(decoded, (byte) 0);
        }
    }

    private static String sha256(Path f) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try (InputStream in = Files.newInputStream(f)) {
            byte[] buf = new byte[64 * 1024];
            int n;
            while ((n = in.read(buf)) > 0) md.update(buf, 0, n);
        }
        return HexFormat.of().formatHex(md.digest());
    }

    private static String esc(String s) {
        return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;");
    }

    private static String run(int timeoutSec, String... cmd) {
        try {
            Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            String out = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
            if (!p.waitFor(timeoutSec, TimeUnit.SECONDS) || p.exitValue() != 0) return null;
            return out;
        } catch (Exception e) {
            return null;
        }
    }
}
