package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.TimeUnit;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;

/**
 * Unattended software install / uninstall / launch. Runs either inside the agent (when it is already
 * elevated) or inside the SYSTEM-level {@link ElevatedRunner}, where there is no desktop and therefore no
 * UAC or installer prompt that could block it.
 */
public final class SoftwareOps {
    private SoftwareOps() {}

    private static final Pattern WINGET_ID = Pattern.compile("[A-Za-z0-9][A-Za-z0-9._+-]{1,127}");
    private static final int INSTALL_TIMEOUT_SEC = 30 * 60;
    private static final HttpClient HTTP = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(15)).build();

    /** Raised for failures whose message is already written for the admin to read. */
    public static final class OpException extends Exception {
        public OpException(String m) { super(m); }
    }

    record Proc(int exit, String out, boolean timedOut) {}

    // ------------------------------------------------------------------ process helper

    /** Runs a process with no stdin, merged output, a timeout, and returns exit code and text (never throws on non-zero). */
    static Proc run(int timeoutSec, List<String> cmd) throws Exception {
        ProcessBuilder pb = new ProcessBuilder(cmd).redirectErrorStream(true);
        pb.redirectInput(ProcessBuilder.Redirect.from(new java.io.File("NUL")));
        Process p = pb.start();
        ByteArrayOutputStream buf = new ByteArrayOutputStream();
        Thread reader = new Thread(() -> {
            try (InputStream in = p.getInputStream()) { in.transferTo(buf); } catch (Exception ignored) { }
        }, "proc-reader");
        reader.setDaemon(true);
        reader.start();
        boolean done = p.waitFor(timeoutSec, TimeUnit.SECONDS);
        if (!done) {
            p.descendants().forEach(ProcessHandle::destroyForcibly);
            p.destroyForcibly();
            reader.join(2000);
            return new Proc(-1, text(buf), true);
        }
        reader.join(3000);
        return new Proc(p.exitValue(), text(buf), false);
    }

    private static String text(ByteArrayOutputStream buf) {
        byte[] b = buf.toByteArray();
        String s;
        // winget writes UTF-8; msiexec/cmd write the OEM code page. Prefer UTF-8 when it decodes cleanly.
        s = new String(b, StandardCharsets.UTF_8);
        if (s.indexOf('\uFFFD') >= 0) s = new String(b, Charset.defaultCharset());
        return s.replaceAll("[\\r\\x08]", "").replaceAll("(?m)^[\\s\\-\\\\|/]{1,3}$\\n?", "");
    }

    /** Extra sentence for failures that are typical of a process without administrator rights. */
    static String elevHint() {
        return Autostart.isAdmin() ? "" : "\nThis agent is not running with administrator rights, so Windows refused to change system-wide software. "
                + "Run the one-time admin setup on this PC (install-autostart.cmd as Administrator) so installs run unattended; see docs/software-and-exam.md.";
    }

    static String tail(String s, int max) {
        if (s == null) return "";
        s = s.trim();
        return s.length() > max ? "..." + s.substring(s.length() - max) : s;
    }

    // ------------------------------------------------------------------ winget

    /** Full path of winget.exe: on PATH for a user, or inside WindowsApps when running as SYSTEM. */
    static String wingetExe() throws OpException {
        try {
            Proc p = run(15, List.of("where.exe", "winget.exe"));
            if (p.exit == 0) {
                String first = p.out.trim().lines().findFirst().orElse("").trim();
                if (!first.isEmpty()) return first; // an app-execution alias is a reparse point that Files.exists() cannot see
            }
        } catch (Exception ignored) { }
        Path apps = Path.of(System.getenv().getOrDefault("ProgramFiles", "C:\\Program Files"), "WindowsApps");
        try (DirectoryStream<Path> ds = Files.newDirectoryStream(apps, "Microsoft.DesktopAppInstaller_*_8wekyb3d8bbwe")) {
            Path best = null;
            for (Path d : ds) {
                if (Files.exists(d.resolve("winget.exe")) && (best == null || d.getFileName().toString().compareTo(best.getFileName().toString()) > 0)) best = d;
            }
            if (best != null) return best.resolve("winget.exe").toString();
        } catch (Exception ignored) { }
        throw new OpException("winget (App Installer) is not installed on this PC. Install \"App Installer\" from the Microsoft Store, "
                + "or upload the program as an .exe/.msi package instead.");
    }

    private static String wingetMeaning(int exit, String out) {
        return switch (exit) {
            case -1978335212 -> "Package not found in the winget sources (0x8A150014). Check the package ID.";
            case -1978335189 -> "ALREADY"; // 0x8A15002B: no newer version / already installed
            case -1978335216 -> "No applicable installer for this PC (architecture, scope or locale).";
            case -1978334975 -> "The installer was cancelled or failed to start (user declined elevation?).";
            case -1978335231 -> "Invalid arguments passed to winget.";
            case -1978335226 -> "winget could not reach its package sources: check this PC's internet access.";
            default -> null;
        };
    }

    public static Map<String, Object> wingetInstall(String id, String name, String scope, String version) throws Exception {
        if (!WINGET_ID.matcher(id).matches()) throw new OpException("Invalid winget package ID: " + id);
        String exe = wingetExe();
        String sc = scope == null || scope.isBlank() ? "machine" : scope;
        Proc p = null;
        String usedScope = sc;
        for (String s : List.of(sc, "")) { // retry once without a scope when the package has no installer for it
            List<String> cmd = new ArrayList<>(List.of(exe, "install", "--id", id, "--exact", "--silent",
                    "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity"));
            if (!s.isEmpty()) { cmd.add("--scope"); cmd.add(s); }
            if (version != null && !version.isBlank()) { cmd.add("--version"); cmd.add(version); }
            p = run(INSTALL_TIMEOUT_SEC, cmd);
            usedScope = s.isEmpty() ? "default" : s;
            if (p.timedOut) throw new OpException("Install timed out after " + INSTALL_TIMEOUT_SEC / 60 + " minutes. Last output:\n" + tail(p.out, 1500));
            boolean noInstallerForScope = p.exit != 0 && !s.isEmpty() && (p.out.contains("No applicable installer") || p.exit == -1978335216);
            if (!noInstallerForScope) break;
        }
        String meaning = wingetMeaning(p.exit, p.out);
        if (p.exit == 0 || "ALREADY".equals(meaning)) {
            Map<String, Object> r = new LinkedHashMap<>();
            r.put("summary", "ALREADY".equals(meaning) ? name + " is already installed" : "Installed " + name + " (" + id + ")");
            r.put("exitCode", p.exit);
            r.put("scope", usedScope);
            r.put("log", tail(p.out, 1500));
            return r;
        }
        String hint = "";
        String low = p.out.toLowerCase(Locale.ROOT);
        if (low.contains("administrator") || low.contains("elevat") || p.exit == -1978334975) {
            hint = "\nThis PC is not set up for unattended installs. Run URDMS admin setup once on this PC (see docs/software-and-exam.md).";
        }
        throw new OpException("winget failed with exit code " + p.exit + (meaning != null ? ": " + meaning : "")
                + hint + "\n" + tail(p.out, 1500));
    }

    public static Map<String, Object> wingetUninstall(String id) throws Exception {
        if (!WINGET_ID.matcher(id).matches()) throw new OpException("Invalid winget package ID");
        Proc p = run(INSTALL_TIMEOUT_SEC, List.of(wingetExe(), "uninstall", "--id", id, "--exact", "--silent",
                "--accept-source-agreements", "--disable-interactivity"));
        if (p.exit != 0) throw new OpException("winget uninstall failed (exit " + p.exit + ")\n" + tail(p.out, 1500));
        return Map.of("summary", "Uninstalled " + id);
    }

    /** Searches winget; returns rows of name/id/version/source. Needs no admin rights. */
    public static List<Map<String, String>> wingetSearch(String query) throws Exception {
        if (query == null || query.isBlank() || query.length() > 100 || !query.matches("[\\p{L}\\p{N} ._+\\-]+"))
            throw new OpException("Enter a search term (letters, digits, spaces, . _ + -)");
        Proc p = run(90, List.of(wingetExe(), "search", query.trim(), "--accept-source-agreements", "--disable-interactivity", "--count", "30"));
        if (p.exit != 0 && !p.out.contains("Id")) {
            if (p.exit == -1978335212) return List.of();
            throw new OpException("winget search failed (exit " + p.exit + ")\n" + tail(p.out, 600));
        }
        List<String> lines = p.out.lines().toList();
        int h = -1;
        for (int i = 0; i < lines.size() - 1; i++) {
            if (lines.get(i).startsWith("Name") && lines.get(i).contains("Id") && lines.get(i + 1).startsWith("---")) { h = i; break; }
        }
        if (h < 0) return List.of();
        String head = lines.get(h);
        int idCol = head.indexOf("Id"), verCol = head.indexOf("Version"), matchCol = head.indexOf("Match"), srcCol = head.indexOf("Source");
        List<Map<String, String>> out = new ArrayList<>();
        for (int i = h + 2; i < lines.size(); i++) {
            String l = lines.get(i);
            if (l.isBlank() || l.length() <= idCol) continue;
            Map<String, String> m = new LinkedHashMap<>();
            m.put("name", cut(l, 0, idCol));
            m.put("id", cut(l, idCol, verCol));
            m.put("version", cut(l, verCol, matchCol >= 0 ? matchCol : srcCol));
            m.put("source", srcCol >= 0 ? cut(l, srcCol, l.length()) : "");
            if (WINGET_ID.matcher(m.get("id")).matches()) out.add(m);
        }
        return out;
    }

    private static String cut(String l, int from, int to) {
        if (from < 0 || from >= l.length()) return "";
        return l.substring(from, to < 0 || to > l.length() ? l.length() : to).trim();
    }

    // ------------------------------------------------------------------ custom installer packages

    /** args: packageId, name, filename, sha256, kind, silentArgs; the file is fetched from the server. */
    public static Map<String, Object> installPackage(AgentConfig cfg, JsonNode a) throws Exception {
        String pid = a.path("packageId").asText();
        String name = a.path("name").asText("package");
        String filename = a.path("filename").asText();
        String sha = a.path("sha256").asText();
        String kind = a.path("kind").asText("auto").toLowerCase(Locale.ROOT);
        String silent = a.path("silentArgs").asText("");
        if (filename.isBlank() || filename.contains("/") || filename.contains("\\") || filename.contains("..") || sha.length() != 64)
            throw new OpException("Invalid installer package definition");
        String ext = filename.toLowerCase(Locale.ROOT);
        boolean msi = ext.endsWith(".msi");
        if (!msi && !ext.endsWith(".exe")) throw new OpException("Only .exe and .msi installers are supported");

        Path root = Path.of(System.getenv().getOrDefault("ProgramData", "C:\\ProgramData"), "URDMS", "installers");
        Path dir = root.resolve(UUID.randomUUID().toString());
        Files.createDirectories(dir);
        Path file = dir.resolve(filename);
        try {
            String url = cfg.serverUrl.replaceAll("/+$", "") + "/api/agents/software/packages/" + URLEncoder.encode(pid, StandardCharsets.UTF_8)
                    + "/file?token=" + URLEncoder.encode(cfg.token, StandardCharsets.UTF_8);
            HttpResponse<Path> resp = HTTP.send(HttpRequest.newBuilder(URI.create(url)).timeout(Duration.ofMinutes(20)).GET().build(),
                    HttpResponse.BodyHandlers.ofFile(file));
            if (resp.statusCode() / 100 != 2) throw new OpException("Could not download the installer from the server (HTTP " + resp.statusCode() + ")");
            String actual = sha256(file);
            if (!actual.equalsIgnoreCase(sha)) throw new OpException("Installer checksum mismatch (expected " + sha + ", got " + actual + "). Nothing was run.");

            List<String> cmd = new ArrayList<>();
            String usedKind = kind;
            if (msi) {
                cmd.addAll(List.of("msiexec.exe", "/i", file.toString()));
                if (silent.isBlank()) { cmd.add("/qn"); cmd.add("/norestart"); } else cmd.addAll(splitArgs(silent));
                usedKind = "msi";
            } else {
                if ("auto".equals(kind)) usedKind = detectKind(file);
                cmd.add(file.toString());
                cmd.addAll(splitArgs(silent.isBlank() ? defaultSwitches(usedKind) : silent));
            }
            Proc p = run(INSTALL_TIMEOUT_SEC, cmd);
            if (p.timedOut) throw new OpException("Installer did not finish within " + INSTALL_TIMEOUT_SEC / 60
                    + " minutes (it may be waiting for input: try different silent arguments). Command: " + String.join(" ", cmd));
            String why = installerExit(p.exit, msi);
            if (!"OK".equals(why)) {
                throw new OpException("Installer exited with code " + p.exit + ": " + why + "\nCommand: " + String.join(" ", cmd) + "\n" + tail(p.out, 1000)
                        + (p.exit == 1603 || p.exit == 1925 || p.exit == 740 || p.exit == 5 ? elevHint() : ""));
            }
            Map<String, Object> r = new LinkedHashMap<>();
            r.put("summary", "Installed " + name + (p.exit == 3010 ? " (restart required)" : ""));
            r.put("exitCode", p.exit);
            r.put("installerType", usedKind);
            r.put("command", String.join(" ", cmd));
            return r;
        } finally {
            try (Stream<Path> w = Files.walk(dir)) { w.sorted(Comparator.reverseOrder()).forEach(x -> x.toFile().delete()); } catch (Exception ignored) { }
        }
    }

    public static String defaultSwitches(String kind) {
        return switch (kind) {
            case "inno" -> "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-";
            case "nsis" -> "/S";
            case "installshield" -> "/s /v\"/qn /norestart\"";
            case "wix" -> "/quiet /norestart";
            default -> "/S"; // most common; the admin can override per package
        };
    }

    /** Looks for the well-known installer framework signatures in the exe (scans the file in blocks). */
    static String detectKind(Path f) {
        String[][] sigs = {{"inno", "Inno Setup"}, {"nsis", "Nullsoft Install System"}, {"installshield", "InstallShield"}, {"wix", "WixBurn"}, {"wix", ".wixburn"}};
        try (InputStream in = Files.newInputStream(f)) {
            byte[] buf = new byte[1 << 20];
            String carry = "";
            int n;
            long total = 0;
            while ((n = in.read(buf)) > 0 && total < 64L << 20) {
                total += n;
                String s = carry + new String(buf, 0, n, StandardCharsets.ISO_8859_1);
                for (String[] sg : sigs) if (s.contains(sg[1])) return sg[0];
                carry = s.substring(Math.max(0, s.length() - 64));
            }
        } catch (Exception ignored) { }
        return "nsis";
    }

    private static String installerExit(int code, boolean msi) {
        return switch (code) {
            case 0, 3010, 1641 -> "OK";
            case 1602 -> "the installation was cancelled";
            case 1603 -> "fatal error during installation (see the Windows Installer log)";
            case 1618 -> "another installation is already in progress on this PC; retry in a few minutes";
            case 1619, 1620 -> "the installer package could not be opened";
            case 1625 -> "blocked by a system policy";
            case 1638 -> "another version of this product is already installed";
            case 740 -> "the installer needs administrator rights, which this agent does not have";
            case 2 -> "unknown command-line switch for this installer; set the correct silent arguments";
            default -> msi ? "Windows Installer error " + code : "installer failed";
        };
    }

    /** Splits a command-line argument string honouring double quotes. */
    static List<String> splitArgs(String s) {
        List<String> out = new ArrayList<>();
        Matcher m = Pattern.compile("(?:[^\\s\"]|\"[^\"]*\")+").matcher(s == null ? "" : s);
        while (m.find()) out.add(m.group());
        return out;
    }

    static String sha256(Path p) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try (InputStream in = new DigestInputStream(Files.newInputStream(p), md)) { in.transferTo(java.io.OutputStream.nullOutputStream()); }
        return HexFormat.of().formatHex(md.digest());
    }

    // ------------------------------------------------------------------ uninstall

    public static Map<String, Object> uninstall(String appKey) throws Exception {
        InstalledApps.App app = InstalledApps.byKey(appKey)
                .orElseThrow(() -> new OpException("App not found on this PC (refresh the app list)"));
        if (app.isStore()) return uninstallStore(app, appKey);
        if (app.uninstallString() == null || app.uninstallString().isBlank() && !(app.quietUninstallString() != null && !app.quietUninstallString().isBlank()))
            throw new OpException(app.name() + " does not register an uninstall command, so it cannot be removed from here.");
        List<String> cmd = new ArrayList<>();
        String how;
        if (app.quietUninstallString() != null && !app.quietUninstallString().isBlank()) {
            cmd.addAll(List.of("cmd.exe", "/c", app.quietUninstallString()));
            how = "quiet uninstall string";
        } else if (InstalledApps.isMsi(app.uninstallString())) {
            Matcher m = Pattern.compile("\\{[0-9A-Fa-f-]{36}\\}").matcher(app.uninstallString());
            if (!m.find()) throw new OpException("Cannot find the MSI product code for " + app.name());
            cmd.addAll(List.of("msiexec.exe", "/x", m.group(), "/qn", "/norestart"));
            how = "msiexec /x";
        } else {
            String u = app.uninstallString().trim();
            String low = u.toLowerCase(Locale.ROOT);
            String sw;
            if (low.contains("unins") && low.contains(".exe")) { sw = " /VERYSILENT /SUPPRESSMSGBOXES /NORESTART"; how = "Inno Setup switches"; }
            else if (low.contains("installshield") || low.contains("setup.exe") && low.contains("-runfromtemp")) { sw = " -silent"; how = "InstallShield switches"; }
            else if (low.contains("uninstall.exe") || low.contains("uninst.exe")) { sw = " /S"; how = "NSIS switch /S"; }
            else throw new OpException(app.name() + " registers no silent uninstall command, so it cannot be removed without showing a window on the PC. "
                    + "Uninstall command: " + u);
            cmd.addAll(List.of("cmd.exe", "/c", u + sw));
        }
        Proc p = run(INSTALL_TIMEOUT_SEC, cmd);
        if (p.timedOut) throw new OpException("Uninstall timed out (the uninstaller may be waiting for input).");
        boolean tolerated = p.exit == 0 || p.exit == 3010 || p.exit == 1641 || p.exit == 1605 || p.exit == 1614;
        if (!tolerated) {
            String why = p.exit == 1618 ? "another installation is in progress; retry shortly" : p.exit == 1603 ? "fatal error during uninstall" : "uninstaller failed";
            throw new OpException("Uninstaller exited with code " + p.exit + " (" + why + ").\n" + tail(p.out, 1000)
                    + (p.exit == 1603 || p.exit == 1925 || p.exit == 740 || p.exit == 5 ? elevHint() : ""));
        }
        // Inno/NSIS uninstallers often hand off to a helper and return at once: wait for the registry entry to vanish.
        boolean gone = false;
        for (int i = 0; i < 60 && !gone; i++) {
            gone = InstalledApps.byKeyFresh(appKey).isEmpty();
            if (!gone) Thread.sleep(1000);
        }
        if (!gone) throw new OpException("The uninstaller finished (exit " + p.exit + ") but " + app.name() + " is still listed as installed. It may need a restart or manual removal.");
        int removed = removeShortcuts(app);
        Map<String, Object> r = new LinkedHashMap<>();
        r.put("summary", "Uninstalled " + app.name() + (p.exit == 3010 ? " (restart required)" : "") + "; removed " + removed + " leftover shortcut(s)");
        r.put("exitCode", p.exit);
        r.put("method", how);
        r.put("verifiedGone", true);
        r.put("shortcutsRemoved", removed);
        return r;
    }

    /** Removes a Microsoft Store (MSIX) app for the user the agent runs as (or for everyone when elevated). */
    private static Map<String, Object> uninstallStore(InstalledApps.App app, String appKey) throws Exception {
        String full = appKey.substring(appKey.lastIndexOf('\\') + 1);
        if (!full.matches("[A-Za-z0-9._~-]+")) throw new OpException("Unexpected package name for " + app.name());
        String ps = "$ErrorActionPreference='Stop'; Remove-AppxPackage -Package '" + full + "'" + (Autostart.isAdmin() ? " -AllUsers" : "");
        Proc p = run(INSTALL_TIMEOUT_SEC, List.of("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps));
        if (p.timedOut) throw new OpException("Removing " + app.name() + " timed out.");
        InstalledApps.invalidateStore();
        if (p.exit != 0 && InstalledApps.byKeyFresh(appKey).isPresent())
            throw new OpException("Windows could not remove " + app.name() + " (exit " + p.exit + ").\n" + tail(p.out, 1000));
        Map<String, Object> r = new LinkedHashMap<>();
        r.put("summary", "Uninstalled " + app.name());
        r.put("exitCode", p.exit);
        r.put("method", "Remove-AppxPackage");
        r.put("verifiedGone", true);
        r.put("shortcutsRemoved", 0);
        return r;
    }

    /** Deletes desktop / Start-menu shortcuts that pointed into the app's folder or are dead and carry its name. */
    static int removeShortcuts(InstalledApps.App app) {
        try {
            List<Path> roots = new ArrayList<>();
            String pd = System.getenv("ProgramData"), pub = System.getenv("PUBLIC");
            if (pd != null) roots.add(Path.of(pd, "Microsoft", "Windows", "Start Menu", "Programs"));
            if (pub != null) roots.add(Path.of(pub, "Desktop"));
            Path users = Path.of(System.getenv().getOrDefault("SystemDrive", "C:") + "\\Users");
            if (Files.isDirectory(users)) {
                try (DirectoryStream<Path> ds = Files.newDirectoryStream(users)) {
                    for (Path u : ds) {
                        roots.add(u.resolve("Desktop"));
                        roots.add(u.resolve("OneDrive").resolve("Desktop"));
                        roots.add(u.resolve("AppData").resolve("Roaming").resolve("Microsoft").resolve("Windows").resolve("Start Menu").resolve("Programs"));
                    }
                }
            }
            List<String> lnks = new ArrayList<>();
            for (Path r : roots) {
                if (!Files.isDirectory(r)) continue;
                try (Stream<Path> w = Files.walk(r, 4)) {
                    w.filter(x -> x.toString().toLowerCase(Locale.ROOT).endsWith(".lnk")).forEach(x -> lnks.add(x.toString()));
                } catch (Exception ignored) { }
            }
            if (lnks.isEmpty()) return 0;
            String ps = "$w=New-Object -ComObject WScript.Shell; foreach($l in $input){ try{ $t=$w.CreateShortcut($l).TargetPath; Write-Output ($l+'|'+$t) }catch{} }";
            ProcessBuilder pb = new ProcessBuilder("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps).redirectErrorStream(true);
            Process proc = pb.start();
            try (var os = proc.getOutputStream()) { os.write(String.join("\r\n", lnks).getBytes(StandardCharsets.UTF_8)); }
            String out = new String(proc.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
            proc.waitFor(60, TimeUnit.SECONDS);
            String loc = app.installLocation() == null ? "" : app.installLocation().replace("/", "\\").replaceAll("\\\\+$", "").toLowerCase(Locale.ROOT);
            String nameLow = app.name().toLowerCase(Locale.ROOT);
            int removed = 0;
            for (String line : out.split("\\R")) {
                int i = line.lastIndexOf('|');
                if (i < 0) continue;
                String lnk = line.substring(0, i).trim(), target = line.substring(i + 1).trim();
                String base = Path.of(lnk).getFileName().toString().toLowerCase(Locale.ROOT).replaceAll("\\.lnk$", "");
                boolean targetGone = !target.isEmpty() && !Files.exists(Path.of(target));
                boolean inFolder = !loc.isEmpty() && loc.length() > 6 && target.toLowerCase(Locale.ROOT).startsWith(loc + "\\");
                boolean sameName = base.equals(nameLow) || nameLow.startsWith(base) && base.length() >= 4;
                if ((inFolder && targetGone) || (targetGone && sameName)) {
                    try { Files.deleteIfExists(Path.of(lnk)); removed++; } catch (Exception ignored) { }
                }
            }
            return removed;
        } catch (Exception e) {
            Log.warn("Shortcut cleanup failed: " + e.getMessage());
            return 0;
        }
    }

    // ------------------------------------------------------------------ launch

    /** Shows a folder (or a file, selected in its folder) in Windows Explorer on this PC. */
    public static String openPath(String path) throws Exception {
        if (path == null || path.isBlank() || path.length() > 500 || path.matches(".*[\\p{Cntrl}\"<>|].*")) throw new OpException("Invalid path");
        Path p = Path.of(path.trim());
        if (Files.isDirectory(p)) new ProcessBuilder("explorer.exe", p.toString()).start();
        else if (Files.exists(p)) new ProcessBuilder("explorer.exe", "/select," + p).start();
        else if (p.getParent() != null && Files.isDirectory(p.getParent())) new ProcessBuilder("explorer.exe", p.getParent().toString()).start();
        else throw new OpException("Folder not found on this PC: " + path);
        return "Opened " + p;
    }

    public static String launch(String appKey, String path) throws Exception {
        String target = path;
        if ((target == null || target.isBlank()) && appKey != null && !appKey.isBlank()) {
            InstalledApps.App app = InstalledApps.byKey(appKey).orElseThrow(() -> new OpException("App not found on this PC (refresh the list)"));
            target = InstalledApps.launchTarget(app);
            if (target == null) throw new OpException("Could not find a program to start for " + app.name() + ".");
        }
        if (target.regionMatches(true, 0, "shell:AppsFolder\\", 0, 17)) {
            new ProcessBuilder("explorer.exe", target).start();
            return "Launched " + target.substring(17);
        }
        Path p = Path.of(target);
        String lower = target.toLowerCase(Locale.ROOT);
        if (!Files.isRegularFile(p)) throw new OpException("File not found: " + target);
        if (!lower.endsWith(".exe") && !lower.endsWith(".lnk")) throw new OpException("Only .exe or .lnk can be launched");
        new ProcessBuilder("cmd.exe", "/c", "start", "", target).start();
        return "Launched " + p.getFileName();
    }
}
