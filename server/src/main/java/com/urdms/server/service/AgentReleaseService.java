package com.urdms.server.service;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Properties;

/**
 * The agent build that lab PCs should be running. An admin publishes the jar from the console (the
 * Windows console ships the matching agent), and agents fetch it when they are told to update.
 *
 * One current release is kept, plus the one it replaced so a bad push can be rolled back by hand.
 */
@Service
public class AgentReleaseService {
    private static final Logger log = LoggerFactory.getLogger(AgentReleaseService.class);
    private final Path dir;
    private final Path siteDownloads;

    public AgentReleaseService(@Value("${urdms.release-dir:./data/agent-release}") String dir,
                               @Value("${urdms.web-root:}") String webRoot) {
        this.dir = Path.of(dir);
        this.siteDownloads = webRoot == null || webRoot.isBlank() ? null : Path.of(webRoot).resolve("downloads");
    }

    /**
     * Deploying the website (deploy/publish-site.sh) drops the agent build next to the installer in downloads/.
     * Pick it up automatically so a deploy is a release: no admin has to open the console and press "Publish".
     */
    @Scheduled(fixedDelay = 60_000, initialDelay = 5_000)
    public void syncFromSite() {
        if (siteDownloads == null) return;
        try {
            Path jar = siteDownloads.resolve("urdms-agent.jar");
            if (!Files.isRegularFile(jar)) return;
            byte[] bytes = Files.readAllBytes(jar);
            String hash = Tokens.sha256Bytes(bytes);
            if (exists() && hash.equalsIgnoreCase(sha256())) return;
            String version = "site";
            Path manifest = siteDownloads.resolve("manifest.json");
            if (Files.isRegularFile(manifest)) {
                var n = new com.fasterxml.jackson.databind.ObjectMapper().readTree(Files.readString(manifest));
                version = n.path("agent").path("version").asText(n.path("version").asText(version));
            }
            publish(bytes, version, "deploy");
            log.info("Agent release {} picked up from the site downloads ({})", version, hash.substring(0, 12));
        } catch (Exception e) {
            log.warn("Could not sync the agent release from the site: {}", e.toString());
        }
    }

    public Path jar() { return dir.resolve("urdms-agent.jar"); }

    private Path meta() { return dir.resolve("release.properties"); }

    public boolean exists() { return Files.isRegularFile(jar()); }

    /** Version, checksum and who published it, or an empty map when nothing has been published yet. */
    public Map<String, Object> info() {
        Map<String, Object> out = new LinkedHashMap<>();
        if (!exists()) return out;
        Properties p = new Properties();
        try (InputStream in = Files.newInputStream(meta())) {
            p.load(in);
        } catch (IOException ignored) {
            // Metadata is a convenience; the jar itself is what matters.
        }
        out.put("version", p.getProperty("version", "unknown"));
        out.put("sha256", p.getProperty("sha256", ""));
        out.put("publishedAt", p.getProperty("publishedAt", ""));
        out.put("publishedBy", p.getProperty("publishedBy", ""));
        try {
            out.put("size", Files.size(jar()));
        } catch (IOException e) {
            out.put("size", 0L);
        }
        return out;
    }

    public String sha256() { return String.valueOf(info().getOrDefault("sha256", "")); }

    /** Stores {@code bytes} as the current release. Returns the new release info. */
    public synchronized Map<String, Object> publish(byte[] bytes, String version, String username) throws IOException {
        if (bytes == null || bytes.length == 0) throw new IllegalArgumentException("Empty upload");
        Files.createDirectories(dir);

        Path staged = dir.resolve("urdms-agent.jar.incoming");
        Files.write(staged, bytes);
        String hash = Tokens.sha256Bytes(bytes);

        if (exists()) Files.move(jar(), dir.resolve("urdms-agent.jar.previous"), StandardCopyOption.REPLACE_EXISTING);
        Files.move(staged, jar(), StandardCopyOption.REPLACE_EXISTING);

        Properties p = new Properties();
        p.setProperty("version", version == null || version.isBlank() ? "unknown" : version.trim());
        p.setProperty("sha256", hash);
        p.setProperty("publishedAt", Instant.now().toString());
        p.setProperty("publishedBy", username == null ? "" : username);
        try (var out = Files.newOutputStream(meta())) {
            p.store(out, "URDMS agent release published from the console");
        }
        return info();
    }
}
