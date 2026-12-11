package com.urdms.agent;

import com.fasterxml.jackson.databind.ObjectMapper;

import java.io.InputStream;
import java.nio.file.Files;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;

/**
 * Administrator self-test of the machine-wide exam lock and the unattended-install task. Run once on a lab PC from an
 * elevated prompt (see tools\admin-selftest.cmd). It applies a harmless exam configuration, checks that the hosts file,
 * firewall rule and browser policies are really there, restores everything, and checks that nothing is left behind.
 */
public final class ExamSelfTest {
    private ExamSelfTest() {}

    private static int failures;

    private static void check(String what, boolean ok) {
        System.out.println((ok ? "  PASS  " : "  FAIL  ") + what);
        if (!ok) failures++;
    }

    private static String run(String... cmd) {
        try {
            Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            String out;
            try (InputStream in = p.getInputStream()) { out = new String(in.readAllBytes()); }
            p.waitFor(30, TimeUnit.SECONDS);
            return out;
        } catch (Exception e) { return ""; }
    }

    public static void main(String[] args) throws Exception {
        System.out.println("URDMS admin self-test");
        if (!Autostart.isAdmin()) { System.out.println("Run this from an Administrator prompt."); System.exit(2); }

        System.out.println("1. Unattended-install task");
        System.out.println("  " + Elevation.setup(true));
        String xml = run("schtasks", "/Query", "/TN", Elevation.TASK, "/XML");
        check("task exists and runs as SYSTEM (S-1-5-18)", xml.contains("S-1-5-18"));
        check("task is on demand (no trigger)", !xml.contains("<LogonTrigger") && !xml.contains("<TimeTrigger"));

        System.out.println("2. Exam system lock");
        var cfg = new ObjectMapper().readTree("{\"blockedSites\":[\"urdms-selftest.example.com\",\"chatgpt.com\"],\"allowedUrls\":[],"
                + "\"blockedApps\":[\"ChatGPT.exe\"],\"maxTabs\":2,\"endsAtMs\":0,\"firewallIps\":false}");
        Object r = ExamSystem.apply(cfg);
        System.out.println("  " + r);
        String hosts = Files.readString(ExamSystem.hostsFile());
        check("hosts file blocks chatgpt.com", hosts.contains("0.0.0.0 chatgpt.com") && hosts.contains("URDMS-EXAM-BEGIN"));
        check("Chrome policy blocks chatgpt.com", run("reg", "query", "HKLM\\SOFTWARE\\Policies\\Google\\Chrome\\URLBlocklist").contains("chatgpt.com"));
        check("Chrome policy disables incognito", run("reg", "query", "HKLM\\SOFTWARE\\Policies\\Google\\Chrome", "/v", "IncognitoModeAvailability").contains("0x1"));
        check("Edge policy blocks chatgpt.com", run("reg", "query", "HKLM\\SOFTWARE\\Policies\\Microsoft\\Edge\\URLBlocklist").contains("chatgpt.com"));
        check("Edge policy disables InPrivate", run("reg", "query", "HKLM\\SOFTWARE\\Policies\\Microsoft\\Edge", "/v", "InPrivateModeAvailability").contains("0x1"));
        check("Firefox policy blocks chatgpt.com", run("reg", "query", "HKLM\\SOFTWARE\\Policies\\Mozilla\\Firefox\\WebsiteFilter\\Block").contains("chatgpt.com"));
        check("Task Manager disabled by policy", run("reg", "query", "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System", "/v", "DisableTaskMgr").contains("0x1"));
        check("Run box disabled by policy", run("reg", "query", "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\Explorer", "/v", "NoRun").contains("0x1"));
        check("system lock record is protected (users cannot write it)", run("icacls", ExamSystem.dir().toString()).contains("BUILTIN\\Users:(OI)(CI)(RX)"));

        System.out.println("3. Restore");
        System.out.println("  " + ExamSystem.restore());
        hosts = Files.readString(ExamSystem.hostsFile());
        check("hosts file is clean", !hosts.contains("URDMS-EXAM") && !hosts.contains("urdms-selftest"));
        check("Chrome/Edge/Firefox policies removed", !run("reg", "query", "HKLM\\SOFTWARE\\Policies\\Google\\Chrome").contains("URLBlocklist")
                && !run("reg", "query", "HKLM\\SOFTWARE\\Policies\\Microsoft\\Edge").contains("URLBlocklist")
                && !run("reg", "query", "HKLM\\SOFTWARE\\Policies\\Mozilla\\Firefox").contains("WebsiteFilter"));
        check("Task Manager policy removed", !run("reg", "query", "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System", "/v", "DisableTaskMgr").contains("0x1"));
        check("no firewall rule left", !run("netsh", "advfirewall", "firewall", "show", "rule", "name=" + ExamSystem.FW_RULE).contains("Rule Name"));
        check("system lock record deleted", !ExamSystem.isApplied());

        System.out.println(failures == 0 ? "ALL CHECKS PASSED" : failures + " CHECK(S) FAILED");
        System.exit(failures == 0 ? 0 : 1);
    }

    static List<String> unused() { return List.of(); }
    static Map<String, Object> unused2() { return Map.of(); }
}
