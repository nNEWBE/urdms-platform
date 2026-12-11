package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.TimeUnit;

/**
 * Unattended elevation. The agent itself runs in the student's session without administrator rights, so an
 * installer would raise a UAC prompt nobody answers. Instead, a one-time admin setup registers an on-demand
 * scheduled task "URDMS Elevated" that runs as SYSTEM (no desktop, so no prompts) and that any user may start.
 *
 * Starting the task carries no instructions. The runner ({@link ElevatedRunner}) asks the server which
 * jobs the lab administrator queued for this PC, so a local user cannot make it run anything.
 */
public final class Elevation {
    private Elevation() {}

    public static final String TASK = "URDMS Elevated";
    /** Actions that need administrator rights and are run through {@link ElevatedActions}. */
    public static final Set<String> ACTIONS = Set.of("install_app", "install_package", "uninstall_app", "batch_uninstall",
            "exam_system_apply", "exam_system_restore");
    private static final ObjectMapper JSON = new ObjectMapper();
    private static final HttpClient HTTP = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(10)).build();

    public static boolean isElevated() { return Autostart.isAdmin(); }

    public static boolean taskExists() {
        try {
            Process p = new ProcessBuilder("schtasks", "/Query", "/TN", TASK).redirectErrorStream(true).start();
            p.getInputStream().readAllBytes();
            return p.waitFor(20, TimeUnit.SECONDS) && p.exitValue() == 0;
        } catch (Exception e) { return false; }
    }

    /** One-line status for the console / admin setup. */
    public static String describe() {
        if (taskExists()) return "Unattended installs: ready (scheduled task \"" + TASK + "\" runs as SYSTEM).";
        if (isElevated()) return "Unattended installs: this agent is elevated, so it installs directly.";
        return "Unattended installs: NOT set up. Run install-autostart.cmd (or urdms-agent.jar --elevation on) once as Administrator.";
    }

    /** Registers (or removes) the SYSTEM task. Needs administrator rights, once per PC. */
    public static String setup(boolean on) throws Exception {
        if (!isElevated()) throw new IllegalStateException("Run this from an Administrator prompt.");
        if (!on) {
            run("schtasks", "/Delete", "/F", "/TN", TASK);
            return "Elevated task removed.";
        }
        Path jar = AgentUpdater.selfJar();
        if (jar == null) throw new IllegalStateException("Cannot find the agent jar (running from classes?)");
        String java = ProcessHandle.current().info().command().orElse("java.exe");
        Path w = Path.of(java).resolveSibling("javaw.exe");
        if (Files.isRegularFile(w)) java = w.toString();
        String args = "--enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir=\"" + Autostart.tmpDir()
                + "\" -cp \"" + jar + "\" com.urdms.agent.ElevatedRunner";
        String xml = """
                <?xml version="1.0" encoding="UTF-16"?>
                <Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
                  <RegistrationInfo><Description>Runs URDMS software installs and exam-mode system changes without any prompt. Started on demand by the agent; it only runs jobs queued by the lab administrator on the server.</Description></RegistrationInfo>
                  <Triggers/>
                  <Principals><Principal id="S"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
                  <Settings>
                    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
                    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
                    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
                    <AllowHardTerminate>true</AllowHardTerminate>
                    <StartWhenAvailable>true</StartWhenAvailable>
                    <AllowStartOnDemand>true</AllowStartOnDemand>
                    <Enabled>true</Enabled>
                    <ExecutionTimeLimit>PT3H</ExecutionTimeLimit>
                  </Settings>
                  <Actions Context="S"><Exec><Command>%s</Command><Arguments>%s</Arguments><WorkingDirectory>%s</WorkingDirectory></Exec></Actions>
                </Task>
                """.formatted(esc(java), esc(args), esc(jar.getParent().toString()));
        Path f = Files.createTempFile("urdms-elev", ".xml");
        try {
            Files.writeString(f, xml, StandardCharsets.UTF_16);
            if (run("schtasks", "/Create", "/F", "/TN", TASK, "/XML", f.toString()) == null) throw new IllegalStateException("schtasks /Create failed");
        } finally { Files.deleteIfExists(f); }
        // Let every signed-in user START the task (read + execute); only administrators and SYSTEM may change it.
        String ps = "$s=New-Object -ComObject Schedule.Service;$s.Connect();$t=$s.GetFolder('\\').GetTask('" + TASK
                + "');$t.SetSecurityDescriptor('D:(A;;FA;;;SY)(A;;FA;;;BA)(A;;GRGX;;;AU)',0)";
        if (run("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps) == null) throw new IllegalStateException("Could not set the task permissions");
        return "Elevated task registered: installs and exam mode now run without prompts on this PC.";
    }

    /** Starts the SYSTEM task. False when it is missing or cannot be started by this user. */
    public static boolean trigger() {
        try {
            Process p = new ProcessBuilder("schtasks", "/Run", "/TN", TASK).redirectErrorStream(true).start();
            String out = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
            boolean ok = p.waitFor(20, TimeUnit.SECONDS) && p.exitValue() == 0;
            if (!ok) Log.warn("Could not start the elevated task: " + out.trim());
            return ok;
        } catch (Exception e) { return false; }
    }

    /** Marker returned by an action that was handed to the SYSTEM runner (which reports the result itself). */
    public static final Object DEFERRED = new Object();

    /**
     * Runs an administrator action. Direct when this process is elevated or no task exists (then installers may
     * show prompts: the error text says so); otherwise hands the job to the SYSTEM runner and returns DEFERRED.
     */
    public static Object runElevated(AgentConfig cfg, String action, JsonNode args) throws Exception {
        String jobId = args.path("jobId").asText("");
        boolean userScope = args.path("appKey").asText("").startsWith("HKCU");
        for (JsonNode k : args.path("appKeys")) if (k.asText("").startsWith("HKCU")) userScope = true; // SYSTEM cannot see per-user installs
        boolean simulate = Boolean.getBoolean("urdms.simulateRunner"); // tests: run the runner inside this JVM instead of the SYSTEM task
        boolean direct = isElevated() || userScope || jobId.isBlank() || (!simulate && !taskExists());
        if (!direct) {
            if (post(cfg, "/api/agents/software/jobs/" + enc(jobId) + "/delegate", Map.of())) {
                if (simulate) {
                    Thread.ofPlatform().daemon().name("simulated-runner").start(() -> ElevatedRunner.main(new String[0]));
                    return DEFERRED;
                }
                if (trigger()) return DEFERRED;
            }
            Log.warn("Could not hand " + action + " to the elevated runner; running it here.");
        }
        return ElevatedActions.run(cfg, action, args);
    }

    // ---- small HTTP helpers shared with ElevatedRunner

    static String enc(String s) { return URLEncoder.encode(s, StandardCharsets.UTF_8); }

    static boolean post(AgentConfig cfg, String path, Object body) {
        try {
            HttpResponse<String> r = HTTP.send(HttpRequest.newBuilder(URI.create(cfg.serverUrl.replaceAll("/+$", "") + path + "?token=" + enc(cfg.token)))
                    .timeout(Duration.ofSeconds(30)).header("Content-Type", "application/json")
                    .POST(HttpRequest.BodyPublishers.ofString(JSON.writeValueAsString(body))).build(), HttpResponse.BodyHandlers.ofString());
            return r.statusCode() / 100 == 2;
        } catch (Exception e) { return false; }
    }

    static JsonNode get(AgentConfig cfg, String path) {
        try {
            HttpResponse<String> r = HTTP.send(HttpRequest.newBuilder(URI.create(cfg.serverUrl.replaceAll("/+$", "") + path + "?token=" + enc(cfg.token)))
                    .timeout(Duration.ofSeconds(30)).GET().build(), HttpResponse.BodyHandlers.ofString());
            if (r.statusCode() != 200 || r.body().isBlank()) return null;
            return JSON.readTree(r.body());
        } catch (Exception e) { return null; }
    }

    private static String esc(String s) { return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;"); }

    private static String run(String... cmd) throws Exception {
        Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
        String out = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
        if (!p.waitFor(60, TimeUnit.SECONDS) || p.exitValue() != 0) { Log.warn(String.join(" ", cmd) + " -> " + out.trim()); return null; }
        return out;
    }

    static List<String> unused() { return List.of(); }
}
