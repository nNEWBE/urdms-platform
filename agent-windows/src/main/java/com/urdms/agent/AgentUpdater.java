package com.urdms.agent;

import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.time.Duration;
import java.util.HexFormat;

/**
 * Replaces this agent with a newer build pushed from the console.
 *
 * Windows keeps a running jar locked, so the swap cannot happen in this process: the new jar is
 * downloaded and verified first, then a small script waits for this JVM to exit, moves the file into
 * place and starts the agent again. If anything fails before that script is launched, nothing has
 * changed and the agent keeps running the old build.
 */
public final class AgentUpdater {
    private AgentUpdater() {}

    /** The jar this JVM is running from, or null when running from classes (dev). */
    public static Path selfJar() {
        try {
            Path p = Path.of(AgentUpdater.class.getProtectionDomain().getCodeSource().getLocation().toURI());
            return Files.isRegularFile(p) && p.toString().endsWith(".jar") ? p : null;
        } catch (Exception e) {
            return null;
        }
    }

    /** SHA-256 of the running jar, so the console can tell exactly which build is on each PC. */
    public static String selfHash() {
        Path jar = selfJar();
        if (jar == null) return "";
        try {
            return sha256(Files.newInputStream(jar));
        } catch (Exception e) {
            return "";
        }
    }

    static String sha256(InputStream in) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try (in) {
            byte[] buf = new byte[1 << 16];
            for (int n; (n = in.read(buf)) > 0; ) md.update(buf, 0, n);
        }
        return HexFormat.of().formatHex(md.digest());
    }

    /**
     * Downloads {@code url}, checks it against {@code expectedSha}, then schedules the swap and exits.
     * Returns the message to report; when it returns normally the agent is about to restart.
     */
    public static String update(String url, String expectedSha) throws Exception {
        Path jar = selfJar();
        if (jar == null) throw new IllegalStateException("Not running from a jar, so there is nothing to replace.");
        if (expectedSha == null || !expectedSha.matches("[0-9a-fA-F]{64}")) {
            throw new IllegalArgumentException("Update needs the sha256 of the new build.");
        }

        Path next = jar.resolveSibling(jar.getFileName() + ".new");
        HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(20)).build();
        HttpResponse<Path> res = http.send(
                HttpRequest.newBuilder(URI.create(url)).timeout(Duration.ofMinutes(10)).GET().build(),
                HttpResponse.BodyHandlers.ofFile(next));
        if (res.statusCode() != 200) {
            Files.deleteIfExists(next);
            throw new IOException("Download failed with HTTP " + res.statusCode());
        }

        String got = sha256(Files.newInputStream(next));
        if (!got.equalsIgnoreCase(expectedSha)) {
            Files.deleteIfExists(next);
            throw new IOException("Downloaded build does not match the expected checksum; keeping the current agent.");
        }
        if (got.equalsIgnoreCase(selfHash())) {
            Files.deleteIfExists(next);
            return "Already running this build.";
        }

        launchSwap(jar, next);
        return "Update verified; restarting into the new build.";
    }

    /** Writes and starts the helper that waits for this JVM to die, swaps the jar and relaunches it. */
    private static void launchSwap(Path jar, Path next) throws Exception {
        long pid = ProcessHandle.current().pid();
        String java = ProcessHandle.current().info().command().orElse("javaw.exe");
        Path backup = jar.resolveSibling(jar.getFileName() + ".bak");
        Path script = jar.resolveSibling("urdms-update.cmd");
        String tmp = System.getenv("ProgramData") == null
                ? System.getProperty("java.io.tmpdir") : System.getenv("ProgramData") + "\\URDMS\\tmp";

        String cmd = """
                @echo off
                rem Written by the URDMS agent to replace itself. Safe to delete.
                set N=0
                :wait
                tasklist /FI "PID eq %1" /NH | find "%1" >nul || goto swap
                set /a N+=1
                if %N% GTR 60 goto giveup
                timeout /t 1 /nobreak >nul
                goto wait
                :swap
                copy /y "%~2" "%~3" >nul
                move /y "%~4" "%~2" >nul || goto restore
                goto run
                :restore
                copy /y "%~3" "%~2" >nul
                :run
                start "" "%~5" --enable-native-access=ALL-UNNAMED -Djdk.net.unixdomain.tmpdir="%~6" -jar "%~2"
                del "%~3" >nul 2>&1
                goto done
                :giveup
                del "%~4" >nul 2>&1
                :done
                del "%~f0" >nul 2>&1
                """;
        Files.writeString(script, cmd, StandardCharsets.UTF_8);

        new ProcessBuilder("cmd.exe", "/c", "start", "", "/min", script.toString(),
                String.valueOf(pid), jar.toString(), backup.toString(), next.toString(), java, tmp)
                .directory(jar.getParent().toFile())
                .start();

        // Give the helper a moment to start watching before this JVM goes away.
        Thread.ofPlatform().daemon().start(() -> {
            try {
                Thread.sleep(1500);
            } catch (InterruptedException ignored) {
            }
            AgentState.clear();
            Runtime.getRuntime().halt(0);
        });
    }
}
