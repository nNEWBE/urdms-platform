package com.urdms.agent;

import com.sun.jna.platform.win32.Advapi32Util;
import com.sun.jna.Library;
import com.sun.jna.Native;
import com.sun.jna.platform.win32.WinReg;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.concurrent.TimeUnit;

/**
 * Starts this agent by itself after a restart, so a lab PC is back online for remote control as soon
 * as someone (or Windows auto-logon) signs in, with nobody opening the console.
 *
 * Screen capture and input injection only work inside a signed-in desktop session (Windows services
 * run in session 0, which has no screen), so the agent starts at logon, not as a boot service:
 * <ul>
 *   <li>Run as administrator: a scheduled task "URDMS Agent" that fires at every user's logon, in that
 *       user's session, with the highest rights the user has (so winget installs still work).</li>
 *   <li>Otherwise: the current user's Run key, which needs no admin rights but only covers this user.</li>
 * </ul>
 * {@link #apply} runs on every start, so a PC that receives this build through a console update
 * registers itself, and a moved or updated app folder keeps pointing at the right jar.
 */
public final class Autostart {
    private Autostart() {}

    static final String TASK = "URDMS Agent";
    private static final String RUN_KEY = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
    private static final String RUN_VALUE = "URDMS Agent";
    /** BUILTIN\Users: the task fires for whoever logs on, in their own session. */
    private static final String USERS_SID = "S-1-5-32-545";

    /** Shared temp folder for the JVM's unix-domain sockets (see run-agent.cmd). */
    static String tmpDir() {
        String pd = System.getenv("ProgramData");
        return pd == null ? System.getProperty("java.io.tmpdir") : pd + "\\URDMS\\tmp";
    }

    /** {@code javaw.exe} next to the java running this agent (the bundled agent\jre in the app folder). */
    private static String javaw() {
        String cmd = ProcessHandle.current().info().command().orElse("javaw.exe");
        Path p = Path.of(cmd);
        Path w = p.resolveSibling("javaw.exe");
        return Files.isRegularFile(w) ? w.toString() : p.toString();
    }

    /** Marks a start by the logon entry: an unpaired agent started that way exits quietly instead of asking to pair. */
    static final String LOGON_ARG = "--logon";

    private static String arguments(Path jar) {
        return "--enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir=\"" + tmpDir() + "\" -jar \"" + jar + "\" " + LOGON_ARG;
    }

    /** shell32!IsUserAnAdmin: true when this process runs elevated (or as an admin with UAC off). */
    private interface Shell extends Library {
        Shell INSTANCE = Native.load("shell32", Shell.class);
        int IsUserAnAdmin();
    }

    static boolean isAdmin() {
        try {
            return Shell.INSTANCE.IsUserAnAdmin() != 0;
        } catch (Throwable t) {
            return false;
        }
    }

    /** Registers or removes the logon start to match {@code enabled}. Never throws. */
    public static void apply(boolean enabled) {
        try {
            Path jar = AgentUpdater.selfJar();
            if (jar == null) return; // dev run from classes: nothing stable to point at
            if (enabled) enable(jar);
            else disable(jar);
        } catch (Throwable t) {
            Log.warn("Auto-start setup failed: " + t.getMessage());
        }
    }

    /** Short human-readable summary for --autostart and the console's Device mode. */
    public static String describe() {
        Path jar = AgentUpdater.selfJar();
        String xml = taskXml();
        if (xml != null && jar != null && xml.contains(jar.toString())) {
            return "Starts at every logon (scheduled task \"" + TASK + "\").";
        }
        String run = runValue();
        if (run != null && jar != null && run.contains(jar.toString())) {
            return "Starts when " + System.getProperty("user.name") + " logs on.";
        }
        return xml != null
                ? "A scheduled task \"" + TASK + "\" exists but starts a different program."
                : "Not set to start automatically.";
    }

    /** Name of the inbound Windows Firewall rules this agent registers for its Java runtime. */
    static final String FIREWALL_RULE = "URDMS Agent";

    /** The java.exe and javaw.exe of the runtime running this agent. */
    private static java.util.List<String> javaPrograms() {
        String cmd = ProcessHandle.current().info().command().orElse(null);
        if (cmd == null) return java.util.List.of();
        Path dir = Path.of(cmd).getParent();
        java.util.List<String> out = new java.util.ArrayList<>();
        for (String n : new String[]{"java.exe", "javaw.exe"}) {
            if (dir != null && Files.isRegularFile(dir.resolve(n))) out.add(dir.resolve(n).toString());
        }
        return out;
    }

    /** True when an enabled inbound allow rule named "URDMS Agent" exists (Windows would otherwise prompt on the first remote session). */
    public static boolean firewallAllowed() {
        try {
            String out = run("netsh", "advfirewall", "firewall", "show", "rule", "name=" + FIREWALL_RULE, "dir=in");
            return out != null; // netsh exits non-zero when no rule matches
        } catch (Throwable t) {
            return false;
        }
    }

    /**
     * Needs administrator rights. Removes every existing rule for this Java runtime (including a "Block"
     * rule Windows saved after someone pressed Cancel on its prompt) and adds one inbound allow rule per
     * program for all profiles, so remote sessions never trigger the "Allow access" pop-up. Never throws.
     */
    public static void ensureFirewall() {
        try {
            if (!isAdmin() || firewallAllowed()) return;
            for (String prog : javaPrograms()) {
                try { run("netsh", "advfirewall", "firewall", "delete", "rule", "name=all", "program=" + prog); } catch (Exception ignore) { }
                run("netsh", "advfirewall", "firewall", "add", "rule", "name=" + FIREWALL_RULE, "dir=in", "action=allow",
                        "program=" + prog, "enable=yes", "profile=any");
            }
            Log.info("Firewall: inbound allow rule \"" + FIREWALL_RULE + "\" registered.");
        } catch (Throwable t) {
            Log.warn("Firewall rule setup failed: " + t.getMessage());
        }
    }

    /** One-line hint for the console when the firewall rule is missing and this process cannot add it; null when fine. */
    public static String firewallHint() {
        if (firewallAllowed()) return null;
        return isAdmin() ? null : "Windows Firewall may ask to allow URDMS on the first remote session. An administrator should click Allow once, "
                + "or run install-autostart.cmd as administrator on this PC.";
    }

    private static void enable(Path jar) throws Exception {
        String command = javaw();
        String args = arguments(jar);
        String existing = taskXml();
        boolean taskOk = existing != null && existing.contains(jar.toString()) && existing.contains(USERS_SID)
                && existing.contains(command) && existing.contains(LOGON_ARG);

        if (isAdmin()) ensureFirewall();
        if (isAdmin() && !taskOk) {
            try {
                createTask(command, args, jar.getParent());
                Log.info("Auto-start: scheduled task \"" + TASK + "\" registered for every logon.");
                taskOk = true;
            } catch (Exception e) {
                Log.warn("Auto-start: could not register the scheduled task (" + e.getMessage() + "); using the Run key.");
            }
        }
        if (taskOk) {
            removeRunValue();
            return;
        }
        // No admin rights: per-user Run key. Harmless if an older task also exists; the instance lock
        // in AgentMain keeps only one agent running.
        String line = "\"" + command + "\" " + args;
        if (!line.equals(runValue())) {
            Advapi32Util.registrySetStringValue(WinReg.HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE, line);
            Log.info("Auto-start: added to this user's Run key (run once as administrator to cover every user).");
        }
    }

    private static void disable(Path jar) throws Exception {
        removeRunValue();
        String xml = taskXml();
        if (xml != null && xml.contains(jar.toString())) { // only our own task, never another program's
            if (isAdmin()) {
                run("schtasks", "/Delete", "/F", "/TN", TASK);
                Log.info("Auto-start: scheduled task removed.");
            } else {
                Log.warn("Auto-start: the scheduled task \"" + TASK + "\" can only be removed by an administrator.");
            }
        }
    }

    private static String runValue() {
        try {
            return Advapi32Util.registryValueExists(WinReg.HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE)
                    ? Advapi32Util.registryGetStringValue(WinReg.HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE) : null;
        } catch (Throwable t) {
            return null;
        }
    }

    private static void removeRunValue() {
        try {
            if (runValue() != null) Advapi32Util.registryDeleteValue(WinReg.HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE);
        } catch (Throwable ignored) { }
    }

    /** The task's XML, or null when there is no such task. */
    private static String taskXml() {
        try {
            Process p = new ProcessBuilder("schtasks", "/Query", "/TN", TASK, "/XML").redirectErrorStream(true).start();
            String out = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
            if (!p.waitFor(20, TimeUnit.SECONDS) || p.exitValue() != 0) return null;
            return out;
        } catch (Exception e) {
            return null;
        }
    }

    private static void createTask(String command, String args, Path workDir) throws Exception {
        String xml = """
                <?xml version="1.0" encoding="UTF-16"?>
                <Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
                  <RegistrationInfo>
                    <Description>Starts the URDMS agent at every logon so this PC is back online for remote control after a restart.</Description>
                  </RegistrationInfo>
                  <Triggers>
                    <LogonTrigger><Enabled>true</Enabled><Delay>PT5S</Delay></LogonTrigger>
                  </Triggers>
                  <Principals>
                    <Principal id="Users"><GroupId>%s</GroupId><RunLevel>HighestAvailable</RunLevel></Principal>
                  </Principals>
                  <Settings>
                    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
                    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
                    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
                    <AllowHardTerminate>true</AllowHardTerminate>
                    <StartWhenAvailable>true</StartWhenAvailable>
                    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
                    <AllowStartOnDemand>true</AllowStartOnDemand>
                    <Enabled>true</Enabled>
                    <Hidden>false</Hidden>
                    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
                    <Priority>5</Priority>
                    <RestartOnFailure><Interval>PT1M</Interval><Count>10</Count></RestartOnFailure>
                  </Settings>
                  <Actions Context="Users">
                    <Exec>
                      <Command>%s</Command>
                      <Arguments>%s</Arguments>
                      <WorkingDirectory>%s</WorkingDirectory>
                    </Exec>
                  </Actions>
                </Task>
                """.formatted(USERS_SID, esc(command), esc(args), esc(workDir.toString()));
        Path f = Files.createTempFile("urdms-task", ".xml");
        try {
            Files.writeString(f, xml, StandardCharsets.UTF_16); // UTF-16 with BOM, as schtasks expects
            String out = run("schtasks", "/Create", "/F", "/TN", TASK, "/XML", f.toString());
            if (out == null) throw new IllegalStateException("schtasks /Create failed");
        } finally {
            Files.deleteIfExists(f);
        }
        lockScheduledTaskAcl();
    }

    /** Restricts "URDMS Agent" scheduled task so standard users cannot disable or delete it. */
    static void lockScheduledTaskAcl() {
        if (!isAdmin()) return;
        try {
            String ps = "$s=New-Object -ComObject Schedule.Service;$s.Connect();$t=$s.GetFolder('\\').GetTask('" + TASK
                    + "');$t.SetSecurityDescriptor('D:(A;;FA;;;SY)(A;;FA;;;BA)(A;;GRGX;;;AU)',0)";
            run("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps);
        } catch (Exception ignored) { }
    }

    private static String esc(String s) {
        return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;");
    }

    /** Runs a command; returns its output, or null when it failed. */
    private static String run(String... cmd) throws Exception {
        Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
        String out = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
        if (!p.waitFor(30, TimeUnit.SECONDS) || p.exitValue() != 0) {
            Log.warn(String.join(" ", cmd) + " -> " + out.trim());
            return null;
        }
        return out;
    }
}
