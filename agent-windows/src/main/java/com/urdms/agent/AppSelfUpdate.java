package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.io.InputStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.TimeUnit;
import java.util.function.BooleanSupplier;

/**
 * Keeps the whole URDMS app (console + agent) on the published version, even on PCs whose installed console is too
 * old to update itself.
 *
 * AgentUpdater only swaps the agent jar. The installed app also has the console window and its own files, and an
 * old console has no update pop-up at all. This class closes that gap from the agent side: it reads
 * downloads/manifest.json from the server, compares it with the version of the installed urdms_controller.exe,
 * and when the PC is behind (and idle) downloads the installer, verifies its SHA-256 and runs it silently. The
 * installer stops the running app, replaces the files and starts the console and the agent again.
 *
 * Runs only for an installed copy (jar lives in {@code <app>\agent\}); a development run does nothing.
 */
public final class AppSelfUpdate {
    private AppSelfUpdate() {}

    private static final ObjectMapper JSON = new ObjectMapper();
    private static final long MIN_GAP_MS = 30 * 60_000L;

    /** Set by ServerConnection: true when nobody is in a remote session on this PC. */
    static volatile BooleanSupplier idle = () -> true;

    private static volatile long lastAttemptAt;
    private static volatile boolean started;

    /** Starts the periodic check (first one shortly after start-up, then every 30 minutes). */
    public static synchronized void start(AgentConfig cfg) {
        if (started || appDir() == null) return;
        started = true;
        Thread t = new Thread(() -> {
            try { Thread.sleep(90_000); } catch (InterruptedException e) { return; }
            while (true) {
                try {
                    String r = check(cfg, false);
                    if (r != null) Log.info("App update: " + r);
                } catch (Throwable e) {
                    Log.warn("App update check failed: " + e);
                }
                try { Thread.sleep(30 * 60_000L); } catch (InterruptedException e) { return; }
            }
        }, "app-self-update");
        t.setDaemon(true);
        t.start();
    }

    /** The folder of the installed app (the one with urdms_controller.exe), or null for a development run. */
    static Path appDir() {
        String test = System.getProperty("urdms.appdir");
        if (test != null && !test.isBlank()) return Path.of(test);
        Path jar = AgentUpdater.selfJar();
        if (jar == null || jar.getParent() == null || jar.getParent().getParent() == null) return null;
        Path dir = jar.getParent().getParent();
        return Files.isRegularFile(dir.resolve("urdms_controller.exe")) ? dir : null;
    }

    /** {major, minor, patch, build} of the installed console, or null when it cannot be read. */
    static int[] installedVersion(Path appDir) {
        String test = System.getProperty("urdms.test.installedVersion");
        if (test != null && !test.isBlank()) return parse(test);
        try {
            Process p = new ProcessBuilder("powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                    "(Get-Item -LiteralPath '" + appDir.resolve("urdms_controller.exe").toString().replace("'", "''")
                            + "').VersionInfo.FileVersion").redirectErrorStream(true).start();
            String out = new String(p.getInputStream().readAllBytes()).trim();
            if (!p.waitFor(30, TimeUnit.SECONDS)) { p.destroyForcibly(); return null; }
            return parse(out);
        } catch (Exception e) {
            return null;
        }
    }

    /** "1.2.3.6", "1,2,3,6" or "1.2.3+6" to {1,2,3,6}; null when there are no numbers. */
    static int[] parse(String s) {
        if (s == null) return null;
        int[] v = new int[4];
        int n = 0;
        for (String part : s.trim().split("[^0-9]+")) {
            if (part.isEmpty()) continue;
            if (n < 4) v[n++] = (int) Math.min(Integer.MAX_VALUE, Long.parseLong(part.length() > 9 ? "999999999" : part));
        }
        return n == 0 ? null : v;
    }

    static int compare(int[] a, int[] b) {
        for (int i = 0; i < 4; i++) if (a[i] != b[i]) return Integer.compare(a[i], b[i]);
        return 0;
    }

    private static volatile String cachedText;

    /** Version string of the installed app for the console ("1.2.3 (build 6)"), or "" when unknown. Cached after the first read. */
    public static String installedVersionText() {
        String c = cachedText;
        if (c != null) return c;
        Path dir = appDir();
        if (dir == null) return cachedText = "";
        int[] v = installedVersion(dir);
        return cachedText = v == null ? "" : v[0] + "." + v[1] + "." + v[2] + " (build " + v[3] + ")";
    }

    /** Reads the installed version in the background so the first hello message never waits for PowerShell. */
    public static void warmUp() {
        Thread t = new Thread(AppSelfUpdate::installedVersionText, "app-version");
        t.setDaemon(true);
        t.start();
    }

    /**
     * Checks the server's manifest and installs the new version when this PC is behind.
     * @param force true for an admin's "update now": skips the idle check and the half-hour gap.
     * @return a one-line result for the console / log, or null when there is nothing to say
     */
    public static synchronized String check(AgentConfig cfg, boolean force) throws Exception {
        Path dir = appDir();
        if (dir == null) return "Not an installed copy of the app, so there is nothing to update.";
        JsonNode m = manifest(cfg);
        if (m == null) return "Could not read the release list from the server.";
        JsonNode win = m.path("windows");
        if (win.isMissingNode() || win.path("file").asText("").isEmpty()) return "The server has no Windows installer published.";

        int[] have = installedVersion(dir);
        if (have == null) return "Could not read the installed app version.";
        int[] want = parse(m.path("version").asText() + "." + m.path("build").asInt());
        if (want == null) return "The release list has no version.";
        String wantText = m.path("version").asText() + " (build " + m.path("build").asInt() + ")";
        if (compare(have, want) >= 0) return force ? "Already on " + installedVersionText() + "." : null;

        long now = System.currentTimeMillis();
        if (!force) {
            if (!idle.getAsBoolean()) return "Update to " + wantText + " waits: someone is connected to this PC.";
            if (ExamMode.active()) return "Update to " + wantText + " waits: exam mode is on.";
            if (now - lastAttemptAt < MIN_GAP_MS) return null;
            // The installer restarts this agent, so remember the attempt on disk: a failing installer must not loop.
            if (recentlyTried(wantText, now)) return null;
        }
        lastAttemptAt = now;
        rememberAttempt(wantText, now);

        boolean allUsers = isUnderProgramFiles(dir);
        if (allUsers && !Autostart.isAdmin()) {
            String msg = "The app is installed for all users, so this update needs administrator rights. Run the new installer once as administrator, "
                    + "or run install-autostart.cmd as administrator so later updates install by themselves.";
            AgentUpdater.report("failed", 0, msg);
            throw new IllegalStateException(msg);
        }

        String url = cfg.serverUrl.replaceAll("/+$", "") + "/downloads/" + win.path("file").asText();
        String sha = win.path("sha256").asText("");
        Path file = download(url, sha, wantText);

        AgentUpdater.report("restarting", 100, "Installing " + wantText + ". The app closes and starts again.");
        Log.info("App update: running the installer for " + wantText);
        try { Thread.sleep(700); } catch (InterruptedException ignored) { }
        new ProcessBuilder(file.toString(), "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CLOSEAPPLICATIONS",
                allUsers ? "/ALLUSERS" : "/CURRENTUSER")
                .redirectErrorStream(true)
                .redirectOutput(ProcessBuilder.Redirect.DISCARD)
                .start();
        return "Installer for " + wantText + " started; the app restarts on the new version.";
    }

    private static Path attemptFile() { return Path.of(Autostart.tmpDir()).resolve("app-update").resolve("last-attempt.txt"); }

    private static boolean recentlyTried(String target, long now) {
        try {
            String[] p = Files.readString(attemptFile()).trim().split("\\|");
            return p.length == 2 && p[0].equals(target) && now - Long.parseLong(p[1]) < MIN_GAP_MS;
        } catch (Exception e) {
            return false;
        }
    }

    private static void rememberAttempt(String target, long now) {
        try {
            Files.createDirectories(attemptFile().getParent());
            Files.writeString(attemptFile(), target + "|" + now);
        } catch (Exception ignored) { }
    }

    private static boolean isUnderProgramFiles(Path dir) {
        String d = dir.toString().toLowerCase(Locale.ROOT);
        for (String env : new String[]{"ProgramFiles", "ProgramFiles(x86)", "ProgramW6432"}) {
            String pf = System.getenv(env);
            if (pf != null && d.startsWith(pf.toLowerCase(Locale.ROOT))) return true;
        }
        return false;
    }

    private static JsonNode manifest(AgentConfig cfg) {
        try {
            HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(15)).build();
            HttpResponse<String> r = http.send(HttpRequest.newBuilder(URI.create(
                    cfg.serverUrl.replaceAll("/+$", "") + "/downloads/manifest.json?t=" + System.currentTimeMillis()))
                    .timeout(Duration.ofSeconds(20)).GET().build(), HttpResponse.BodyHandlers.ofString());
            return r.statusCode() == 200 ? JSON.readTree(r.body()) : null;
        } catch (Exception e) {
            return null;
        }
    }

    /** Downloads the installer with progress reports and checks its SHA-256. */
    private static Path download(String url, String sha256, String versionText) throws Exception {
        Path dir = Path.of(Autostart.tmpDir()).resolve("app-update");
        Files.createDirectories(dir);
        Path file = dir.resolve("URDMS-Setup.exe");
        AgentUpdater.report("downloading", 0, "Downloading version " + versionText);
        try {
            HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(20)).build();
            HttpResponse<InputStream> res = http.send(HttpRequest.newBuilder(URI.create(url)).timeout(Duration.ofMinutes(20)).GET().build(),
                    HttpResponse.BodyHandlers.ofInputStream());
            if (res.statusCode() != 200) {
                res.body().close();
                throw new IllegalStateException("Download failed with HTTP " + res.statusCode());
            }
            long total = res.headers().firstValueAsLong("Content-Length").orElse(-1);
            long got = 0, lastAt = 0;
            int last = -1;
            try (InputStream in = res.body(); var out = Files.newOutputStream(file)) {
                byte[] buf = new byte[1 << 16];
                for (int n; (n = in.read(buf)) > 0; ) {
                    out.write(buf, 0, n);
                    got += n;
                    int pct = total > 0 ? (int) Math.min(99, got * 100 / total) : 0;
                    long now = System.currentTimeMillis();
                    if (pct != last && now - lastAt >= 500) {
                        last = pct;
                        lastAt = now;
                        AgentUpdater.report("downloading", pct, "Downloading version " + versionText);
                    }
                }
            }
            AgentUpdater.report("verifying", 100, "Checking the download");
            if (sha256 != null && !sha256.isBlank() && !AgentUpdater.sha256(Files.newInputStream(file)).equalsIgnoreCase(sha256)) {
                throw new IllegalStateException("The downloaded installer does not match the checksum on the server. Nothing was changed.");
            }
        } catch (Exception e) {
            Files.deleteIfExists(file);
            AgentUpdater.report("failed", 0, "App update failed: " + e.getMessage());
            throw e;
        }
        return file;
    }
}
