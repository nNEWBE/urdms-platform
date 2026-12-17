package com.urdms.server.service;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import java.io.InputStream;
import java.io.OutputStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.time.Duration;
import java.util.HexFormat;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.regex.Pattern;

/**
 * Keeps a copy of the hosted site's Windows release in this server's downloads/ folder, for a server on a lab
 * network (the teacher's PC). Lab PCs connected to it check this server for updates, not the website, and often
 * have no internet. Whenever this server can reach the website it fetches the newer installer and agent, checks
 * their SHA-256 and then writes manifest.json, so {@link AppUpdateWatcher} and {@link AgentReleaseService} update
 * the lab PCs from here exactly as the hosted server does. Android entries are left out (no APKs are mirrored).
 *
 * Off unless urdms.update-source is set; the console sets it when it starts its built-in server.
 */
@Service
public class UpdateMirror {
    private static final Logger log = LoggerFactory.getLogger(UpdateMirror.class);
    private static final Pattern SAFE_NAME = Pattern.compile("[A-Za-z0-9._-]{1,100}");
    private static final Pattern SHA = Pattern.compile("[0-9a-fA-F]{64}");

    private final String source;
    private final Path downloads;
    private final ObjectMapper json = new ObjectMapper();
    private final AtomicBoolean running = new AtomicBoolean();
    private final HttpClient http = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(10))
            .followRedirects(HttpClient.Redirect.NORMAL)
            .build();

    public UpdateMirror(@Value("${urdms.update-source:}") String source, @Value("${urdms.web-root:}") String webRoot) {
        boolean on = source != null && !source.isBlank() && webRoot != null && !webRoot.isBlank();
        this.source = on ? source.trim().replaceAll("/+$", "") : null;
        this.downloads = on ? Path.of(webRoot).resolve("downloads") : null;
    }

    /** Shortly after start-up, then every 15 minutes. Offline is normal on a lab network: it just tries again. */
    @Scheduled(fixedDelay = 15 * 60_000, initialDelay = 20_000)
    public void sync() {
        if (source == null || !running.compareAndSet(false, true)) return;
        try {
            JsonNode remote = fetchManifest();
            if (remote == null) return;
            JsonNode local = readLocal();
            if (local != null && id(local).equals(id(remote)) && filesPresent(local)) return;

            Files.createDirectories(downloads);
            ObjectNode out = json.createObjectNode();
            remote.fields().forEachRemaining(e -> {
                if (!e.getKey().startsWith("android")) out.set(e.getKey(), e.getValue());
            });
            for (String key : new String[]{"windows", "agent"}) {
                JsonNode entry = remote.path(key);
                if (entry.isMissingNode()) continue;
                if (!fetchFile(entry)) {
                    // Keep the old manifest (never advertise a file this server does not have) and retry next time.
                    log.warn("Update mirror: {} could not be copied; will retry", key);
                    return;
                }
            }
            out.put("mirroredFrom", source);
            Path tmp = downloads.resolve("manifest.json.part");
            Files.writeString(tmp, json.writeValueAsString(out));
            Files.move(tmp, downloads.resolve("manifest.json"), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            log.info("Update mirror: release {} copied from {}", id(remote), source);
        } catch (Exception e) {
            log.warn("Update mirror failed: {}", e.toString());
        } finally {
            running.set(false);
        }
    }

    private JsonNode fetchManifest() {
        try {
            HttpResponse<String> r = http.send(HttpRequest.newBuilder(URI.create(source + "/downloads/manifest.json?t=" + System.currentTimeMillis()))
                    .timeout(Duration.ofSeconds(20)).GET().build(), HttpResponse.BodyHandlers.ofString());
            if (r.statusCode() != 200) return null;
            JsonNode n = json.readTree(r.body());
            return n.path("version").asText("").isEmpty() ? null : n;
        } catch (Exception e) {
            log.debug("Update mirror: {} not reachable ({})", source, e.toString());
            return null;
        }
    }

    private JsonNode readLocal() {
        try {
            Path m = downloads.resolve("manifest.json");
            return Files.isRegularFile(m) ? json.readTree(Files.readString(m)) : null;
        } catch (Exception e) {
            return null;
        }
    }

    private static String id(JsonNode m) {
        return m.path("version").asText() + "+" + m.path("build").asText() + "@" + m.path("publishedAt").asText();
    }

    private boolean filesPresent(JsonNode m) {
        for (String key : new String[]{"windows", "agent"}) {
            JsonNode e = m.path(key);
            if (e.isMissingNode()) continue;
            String name = e.path("file").asText("");
            if (!SAFE_NAME.matcher(name).matches() || !Files.isRegularFile(downloads.resolve(name))) return false;
        }
        return true;
    }

    /** Downloads one release file unless the copy here already has the right checksum. True when it is in place. */
    private boolean fetchFile(JsonNode entry) throws Exception {
        String name = entry.path("file").asText("");
        String want = entry.path("sha256").asText("");
        if (!SAFE_NAME.matcher(name).matches() || name.startsWith(".") || !SHA.matcher(want).matches()) return false;
        Path target = downloads.resolve(name);
        if (Files.isRegularFile(target) && want.equalsIgnoreCase(sha256(target))) return true;

        Path part = downloads.resolve(name + ".part");
        HttpResponse<InputStream> r = http.send(HttpRequest.newBuilder(URI.create(source + "/downloads/" + name))
                .timeout(Duration.ofMinutes(30)).GET().build(), HttpResponse.BodyHandlers.ofInputStream());
        if (r.statusCode() != 200) {
            r.body().close();
            return false;
        }
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try (InputStream in = r.body(); OutputStream os = Files.newOutputStream(part)) {
            byte[] buf = new byte[1 << 16];
            for (int n; (n = in.read(buf)) > 0; ) {
                md.update(buf, 0, n);
                os.write(buf, 0, n);
            }
        }
        if (!want.equalsIgnoreCase(HexFormat.of().formatHex(md.digest()))) {
            Files.deleteIfExists(part);
            log.warn("Update mirror: {} failed its checksum, discarded", name);
            return false;
        }
        Files.move(part, target, StandardCopyOption.REPLACE_EXISTING);
        return true;
    }

    private static String sha256(Path f) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try (InputStream in = Files.newInputStream(f)) {
            byte[] buf = new byte[1 << 16];
            for (int n; (n = in.read(buf)) > 0; ) md.update(buf, 0, n);
        }
        return HexFormat.of().formatHex(md.digest());
    }
}
