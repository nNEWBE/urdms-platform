package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.sun.jna.platform.win32.Advapi32Util;
import com.sun.jna.platform.win32.WinReg;

import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;

/**
 * The machine-wide half of exam mode (hosts file, firewall rules, Chrome/Edge/Firefox policies). Needs
 * administrator rights, so it runs in {@link ElevatedActions}. Every change is recorded in a protected file so
 * {@link #restore()} can put the PC back exactly as it was, even after a reboot and without the server.
 */
public final class ExamSystem {
    private ExamSystem() {}

    private static final ObjectMapper JSON = new ObjectMapper();
    static final String BEGIN = "# URDMS-EXAM-BEGIN (managed by the lab server; removed when the exam ends)";
    static final String END = "# URDMS-EXAM-END";
    static final String FW_RULE = "URDMS-EXAM";
    /** Registry locations this class may write or delete, so a tampered state file cannot make SYSTEM touch anything else. */
    private static final List<String> ALLOWED_PREFIXES = List.of("SOFTWARE\\Policies\\Google\\Chrome", "SOFTWARE\\Policies\\Microsoft\\Edge",
            "SOFTWARE\\Policies\\Mozilla\\Firefox", "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System",
            "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\Explorer", "SOFTWARE\\Policies\\Microsoft\\Windows\\System");

    static Path dir() {
        String pd = System.getenv().getOrDefault("ProgramData", "C:\\ProgramData");
        return Path.of(pd, "URDMS", "exam");
    }

    static Path stateFile() { return dir().resolve("system.json"); }

    static Path hostsFile() {
        return Path.of(System.getenv().getOrDefault("SystemRoot", "C:\\Windows"), "System32", "drivers", "etc", "hosts");
    }

    public static boolean isApplied() { return Files.exists(stateFile()); }

    /** args: blockedSites[], allowedUrls[], blockedApps[] (exe names), maxTabs, endsAtMs, firewallIps */
    public static Map<String, Object> apply(JsonNode a) throws Exception {
        if (!Autostart.isAdmin()) throw new SoftwareOps.OpException("Exam mode needs the administrator setup on this PC (hosts file, firewall and browser policies are machine-wide). See docs/software-and-exam.md.");
        if (isApplied()) restore(); // never stack on top of an earlier run
        Files.createDirectories(dir());
        List<String> sites = strings(a.path("blockedSites"));
        List<String> allowed = strings(a.path("allowedUrls"));
        List<String> apps = strings(a.path("blockedApps"));
        boolean ips = a.path("firewallIps").asBoolean(false);

        ObjectNode state = JSON.createObjectNode();
        state.put("appliedAt", System.currentTimeMillis());
        state.put("endsAt", a.path("endsAtMs").asLong(0));
        ArrayNode regs = state.putArray("regs");

        // 1. hosts file
        List<String> domains = new ArrayList<>();
        for (String s : sites) {
            String d = domainOf(s);
            if (d != null && !domains.contains(d)) { domains.add(d); }
        }
        writeHosts(domains);
        state.put("hosts", true);

        // 2. firewall
        int rules = 0;
        for (Path exe : findApps(apps)) {
            if (netsh("advfirewall", "firewall", "add", "rule", "name=" + FW_RULE, "dir=out", "action=block", "program=" + exe, "enable=yes")) rules++;
        }
        if (ips) {
            Set<String> addrs = new TreeSet<>();
            for (String d : domains) {
                for (String h : new String[]{d, "www." + d}) {
                    try { for (java.net.InetAddress ad : java.net.InetAddress.getAllByName(h)) if (!ad.isSiteLocalAddress() && !ad.isLoopbackAddress() && !ad.isAnyLocalAddress()) addrs.add(ad.getHostAddress()); }
                    catch (Exception ignored) { }
                }
            }
            List<String> list = new ArrayList<>(addrs);
            for (int i = 0; i < list.size(); i += 200) {
                String chunk = String.join(",", list.subList(i, Math.min(list.size(), i + 200)));
                if (netsh("advfirewall", "firewall", "add", "rule", "name=" + FW_RULE, "dir=out", "action=block", "remoteip=" + chunk, "enable=yes")) rules++;
            }
        }
        state.put("firewallRules", rules);

        // 3. browser policies
        List<String> urlBlock = new ArrayList<>(domains);
        if (!allowed.isEmpty()) urlBlock.add("*");
        boolean limitedTabs = a.path("maxTabs").asInt(0) > 0;
        browserPolicies(state, regs, "SOFTWARE\\Policies\\Google\\Chrome", "IncognitoModeAvailability", urlBlock, allowed, limitedTabs);
        browserPolicies(state, regs, "SOFTWARE\\Policies\\Microsoft\\Edge", "InPrivateModeAvailability", urlBlock, allowed, limitedTabs);
        firefoxPolicies(regs, urlBlock, allowed);

        machinePolicies(regs);

        Files.writeString(stateFile(), JSON.writerWithDefaultPrettyPrinter().writeValueAsString(state));
        // Standard users may read but not change the record SYSTEM acts on later.
        run(30, "icacls", dir().toString(), "/inheritance:r", "/grant:r", "*S-1-5-18:(OI)(CI)F", "*S-1-5-32-544:(OI)(CI)F", "*S-1-5-32-545:(OI)(CI)RX");
        run(15, "ipconfig", "/flushdns");
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("summary", "Exam system lock applied: " + domains.size() + " site(s) in hosts, " + rules + " firewall rule(s), browser policies set");
        out.put("domains", domains.size());
        out.put("firewallRules", rules);
        return out;
    }

    /** Puts hosts, firewall and browser policies back. Safe to call when nothing is applied. */
    public static Map<String, Object> restore() throws Exception {
        if (!Autostart.isAdmin()) throw new SoftwareOps.OpException("Restoring the exam lock needs administrator rights.");
        List<String> done = new ArrayList<>();
        removeHosts();
        done.add("hosts");
        run(30, "netsh", "advfirewall", "firewall", "delete", "rule", "name=" + FW_RULE);
        done.add("firewall");
        if (Files.exists(stateFile())) {
            JsonNode st = JSON.readTree(Files.readString(stateFile()));
            JsonNode regs = st.path("regs");
            for (int i = regs.size() - 1; i >= 0; i--) restoreKey(regs.get(i));
            done.add("browser policies");
            Files.deleteIfExists(stateFile());
        }
        run(15, "ipconfig", "/flushdns");
        return Map.of("summary", "Exam system lock removed: " + String.join(", ", done), "restored", done);
    }

    /** Offline safety net: the runner calls this on every start, so a PC whose exam timer expired heals itself. */
    public static void restoreIfExpired() {
        try {
            if (!isApplied() || !Autostart.isAdmin()) return;
            long ends = JSON.readTree(Files.readString(stateFile())).path("endsAt").asLong(0);
            if (ends > 0 && System.currentTimeMillis() > ends + 60_000) {
                Log.info("Exam timer expired - removing the system lock.");
                restore();
            }
        } catch (Throwable t) { Log.warn("restoreIfExpired: " + t.getMessage()); }
    }

    // ------------------------------------------------------------------ hosts

    static void writeHosts(List<String> domains) throws Exception {
        Path h = hostsFile();
        String cur = Files.exists(h) ? Files.readString(h, StandardCharsets.UTF_8) : "";
        cur = stripBlock(cur);
        StringBuilder sb = new StringBuilder(cur);
        if (!cur.isEmpty() && !cur.endsWith("\n")) sb.append("\r\n");
        sb.append(BEGIN).append("\r\n");
        for (String d : domains) {
            sb.append("0.0.0.0 ").append(d).append("\r\n").append(":: ").append(d).append("\r\n");
            if (!d.startsWith("www.")) sb.append("0.0.0.0 www.").append(d).append("\r\n").append(":: www.").append(d).append("\r\n");
        }
        sb.append(END).append("\r\n");
        Files.writeString(h, sb.toString(), StandardCharsets.UTF_8);
    }

    static void removeHosts() throws Exception {
        Path h = hostsFile();
        if (!Files.exists(h)) return;
        String cur = Files.readString(h, StandardCharsets.UTF_8);
        String stripped = stripBlock(cur);
        if (!stripped.equals(cur)) Files.writeString(h, stripped, StandardCharsets.UTF_8);
    }

    static String stripBlock(String s) {
        int b = s.indexOf("# URDMS-EXAM-BEGIN");
        while (b >= 0) {
            int e = s.indexOf(END, b);
            if (e < 0) { s = s.substring(0, b); break; }
            int eol = s.indexOf('\n', e);
            s = s.substring(0, b) + (eol < 0 ? "" : s.substring(eol + 1));
            b = s.indexOf("# URDMS-EXAM-BEGIN");
        }
        return s;
    }

    static String domainOf(String s) {
        if (s == null) return null;
        String d = s.trim().toLowerCase(Locale.ROOT).replaceFirst("^[a-z]+://", "").replaceFirst("^\\*\\.", "");
        int slash = d.indexOf('/');
        if (slash >= 0) d = d.substring(0, slash);
        d = d.replaceFirst(":\\d+$", "");
        return d.matches("[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?") && d.contains(".") ? d : null;
    }

    // ------------------------------------------------------------------ browser policies

    private static void browserPolicies(ObjectNode state, ArrayNode regs, String base, String privateValue, List<String> block, List<String> allow, boolean tabs) {
        Map<String, Object> vals = new LinkedHashMap<>();
        vals.put(privateValue, 1);               // no incognito / InPrivate
        vals.put("DeveloperToolsAvailability", 2); // no dev tools
        vals.put("BrowserGuestModeEnabled", 0);
        vals.put("BrowserAddProfileEnabled", 0);
        vals.put("DnsOverHttpsMode", "off");     // so the hosts file cannot be bypassed with DoH
        vals.put("TaskManagerEndProcessEnabled", 0);
        if (base.endsWith("Edge")) vals.put("HubsSidebarEnabled", 0);
        setValues(regs, base, vals);
        setList(regs, base + "\\ExtensionInstallBlocklist", List.of("*"));
        setList(regs, base + "\\URLBlocklist", block);
        if (!allow.isEmpty()) setList(regs, base + "\\URLAllowlist", allow);
    }

    /**
     * The Windows lock-down policies, machine-wide: Task Manager, Run box, Start-menu shutdown, Win key shortcuts,
     * command prompt, and a list of programs Explorer may not start. Written here (not only per user) because the
     * per-user policy key cannot always be written by a standard user, and so they also hold for a user who signs in
     * while the exam is running.
     */
    private static void machinePolicies(ArrayNode regs) {
        String pol = "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies";
        Map<String, Object> sys = new LinkedHashMap<>();
        sys.put("DisableTaskMgr", 1);
        sys.put("DisableLockWorkstation", 1);
        sys.put("DisableChangePassword", 1);
        sys.put("DisableRegistryTools", 1);
        setValues(regs, pol + "\\System", sys);
        Map<String, Object> ex = new LinkedHashMap<>();
        ex.put("NoRun", 1);
        ex.put("NoClose", 1);
        ex.put("NoLogoff", 1);
        ex.put("NoWinKeys", 1);
        ex.put("NoControlPanel", 1);
        ex.put("NoTrayContextMenu", 1);
        ex.put("DisallowRun", 1);
        setValues(regs, pol + "\\Explorer", ex);
        setList(regs, pol + "\\Explorer\\DisallowRun", ExamMode.DISALLOWED);
        setValues(regs, "SOFTWARE\\Policies\\Microsoft\\Windows\\System", Map.of("DisableCMD", 2));
    }

    private static void firefoxPolicies(ArrayNode regs, List<String> block, List<String> allow) {
        String base = "SOFTWARE\\Policies\\Mozilla\\Firefox";
        Map<String, Object> vals = new LinkedHashMap<>();
        vals.put("DisablePrivateBrowsing", 1);
        vals.put("DisableDeveloperTools", 1);
        vals.put("BlockAboutConfig", 1);
        vals.put("DisableSafeMode", 1);
        vals.put("ExtensionSettings", "{\"*\":{\"installation_mode\":\"blocked\"}}");
        setValues(regs, base, vals);
        List<String> patterns = new ArrayList<>();
        for (String d : block) { if (d.equals("*")) patterns.add("<all_urls>"); else { patterns.add("*://" + d + "/*"); patterns.add("*://*." + d + "/*"); } }
        setList(regs, base + "\\WebsiteFilter\\Block", patterns);
        if (!allow.isEmpty()) {
            List<String> ex = new ArrayList<>();
            for (String u : allow) { String d = domainOf(u); if (d != null) { ex.add("*://" + d + "/*"); ex.add("*://*." + d + "/*"); } }
            setList(regs, base + "\\WebsiteFilter\\Exceptions", ex);
        }
        setValuesDword(regs, base + "\\DNSOverHTTPS", Map.of("Enabled", 0, "Locked", 1));
    }

    private static void setValuesDword(ArrayNode regs, String path, Map<String, Object> v) { setValues(regs, path, v); }

    private static void setList(ArrayNode regs, String path, List<String> items) {
        if (items.isEmpty()) return;
        Map<String, Object> vals = new LinkedHashMap<>();
        for (int i = 0; i < items.size(); i++) vals.put(String.valueOf(i + 1), items.get(i));
        setValues(regs, path, vals, true);
    }

    private static void setValues(ArrayNode regs, String path, Map<String, Object> vals) { setValues(regs, path, vals, false); }

    /** Records the key's previous contents in {@code regs}, then writes the values (list keys are replaced wholesale). */
    private static void setValues(ArrayNode regs, String path, Map<String, Object> vals, boolean replaceAll) {
        checkAllowed(path);
        try {
            WinReg.HKEY root = WinReg.HKEY_LOCAL_MACHINE;
            ObjectNode rec = regs.addObject();
            rec.put("path", path);
            boolean existed = Advapi32Util.registryKeyExists(root, path);
            rec.put("existed", existed);
            ObjectNode before = rec.putObject("before");
            if (existed) {
                for (Map.Entry<String, Object> e : Advapi32Util.registryGetValues(root, path).entrySet()) {
                    if (e.getValue() instanceof Integer i) { before.putObject(e.getKey()).put("t", "d").put("v", i); }
                    else if (e.getValue() instanceof String s) { before.putObject(e.getKey()).put("t", "s").put("v", s); }
                }
            }
            if (!existed) createKeyTree(root, path);
            if (replaceAll && existed) for (String n : new ArrayList<>(Advapi32Util.registryGetValues(root, path).keySet())) Advapi32Util.registryDeleteValue(root, path, n);
            for (Map.Entry<String, Object> e : vals.entrySet()) {
                if (e.getValue() instanceof Integer i) Advapi32Util.registrySetIntValue(root, path, e.getKey(), i);
                else Advapi32Util.registrySetStringValue(root, path, e.getKey(), String.valueOf(e.getValue()));
            }
        } catch (Exception e) {
            Log.warn("Policy write failed for " + path + ": " + e.getMessage());
        }
    }

    private static void createKeyTree(WinReg.HKEY root, String path) {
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

    private static void restoreKey(JsonNode rec) {
        try {
            String path = rec.path("path").asText();
            checkAllowed(path);
            WinReg.HKEY root = WinReg.HKEY_LOCAL_MACHINE;
            if (Advapi32Util.registryKeyExists(root, path)) {
                for (String n : new ArrayList<>(Advapi32Util.registryGetValues(root, path).keySet())) {
                    JsonNode b = rec.path("before").path(n);
                    // keep an administrator's own earlier value; remove only what we added or changed
                    if (b.isMissingNode()) Advapi32Util.registryDeleteValue(root, path, n);
                }
            }
            if (rec.path("existed").asBoolean()) {
                Iterator<Map.Entry<String, JsonNode>> it = rec.path("before").fields();
                if (!Advapi32Util.registryKeyExists(root, path)) createKeyTree(root, path);
                while (it.hasNext()) {
                    Map.Entry<String, JsonNode> e = it.next();
                    if ("d".equals(e.getValue().path("t").asText())) Advapi32Util.registrySetIntValue(root, path, e.getKey(), e.getValue().path("v").asInt());
                    else Advapi32Util.registrySetStringValue(root, path, e.getKey(), e.getValue().path("v").asText());
                }
            } else {
                deleteIfEmpty(root, path);
            }
        } catch (Exception e) {
            Log.warn("Policy restore failed: " + e.getMessage());
        }
    }

    /** Removes the key we created and then any empty parent keys down to (not including) the Policies vendor root. */
    private static void deleteIfEmpty(WinReg.HKEY root, String path) {
        String cur = path;
        while (cur.contains("\\") && ALLOWED_PREFIXES.stream().anyMatch(cur::startsWith)) {
            try {
                if (!Advapi32Util.registryKeyExists(root, cur)) { cur = cur.substring(0, cur.lastIndexOf('\\')); continue; }
                if (Advapi32Util.registryGetKeys(root, cur).length > 0 || !Advapi32Util.registryGetValues(root, cur).isEmpty()) return;
                Advapi32Util.registryDeleteKey(root, cur);
            } catch (Exception e) { return; }
            cur = cur.substring(0, cur.lastIndexOf('\\'));
            if (ALLOWED_PREFIXES.contains(cur)) { // vendor-level key (Chrome / Edge / Firefox): remove when empty too
                try {
                    if (Advapi32Util.registryKeyExists(root, cur) && Advapi32Util.registryGetKeys(root, cur).length == 0 && Advapi32Util.registryGetValues(root, cur).isEmpty())
                        Advapi32Util.registryDeleteKey(root, cur);
                } catch (Exception ignored) { }
                return;
            }
        }
    }

    private static void checkAllowed(String path) {
        if (ALLOWED_PREFIXES.stream().noneMatch(path::startsWith) || path.contains("..")) throw new SecurityException("Registry path not allowed: " + path);
    }

    // ------------------------------------------------------------------ helpers

    private static List<String> strings(JsonNode n) {
        List<String> out = new ArrayList<>();
        if (n != null && n.isArray()) for (JsonNode x : n) if (!x.asText("").isBlank()) out.add(x.asText().trim());
        return out;
    }

    /** Finds installed copies of the named executables (per-user and machine-wide program folders, shallow search). */
    private static List<Path> findApps(List<String> exeNames) {
        Set<String> want = new HashSet<>();
        for (String n : exeNames) want.add(n.toLowerCase(Locale.ROOT));
        List<Path> roots = new ArrayList<>();
        for (String v : new String[]{"ProgramFiles", "ProgramFiles(x86)"}) if (System.getenv(v) != null) roots.add(Path.of(System.getenv(v)));
        try (DirectoryStream<Path> users = Files.newDirectoryStream(Path.of(System.getenv().getOrDefault("SystemDrive", "C:") + "\\Users"))) {
            for (Path u : users) { roots.add(u.resolve("AppData\\Local\\Programs")); roots.add(u.resolve("AppData\\Local")); }
        } catch (Exception ignored) { }
        List<Path> found = new ArrayList<>();
        for (Path r : roots) {
            if (!Files.isDirectory(r)) continue;
            try (Stream<Path> w = Files.walk(r, 3)) {
                w.filter(p -> p.getFileName() != null && want.contains(p.getFileName().toString().toLowerCase(Locale.ROOT))).forEach(found::add);
            } catch (Exception ignored) { }
        }
        return found;
    }

    private static boolean netsh(String... args) {
        List<String> c = new ArrayList<>(List.of("netsh"));
        c.addAll(Arrays.asList(args));
        return run(30, c.toArray(new String[0])) == 0;
    }

    private static int run(int sec, String... cmd) {
        try {
            Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            try (InputStream in = p.getInputStream()) { in.readAllBytes(); }
            if (!p.waitFor(sec, TimeUnit.SECONDS)) { p.destroyForcibly(); return -1; }
            return p.exitValue();
        } catch (Exception e) { return -1; }
    }
}
