package com.urdms.server.service;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.ws.Hub;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import java.nio.file.Files;
import java.nio.file.Path;

/**
 * Watches downloads/manifest.json (written by deploy/publish-site.sh). When a deploy changes the version, every
 * connected console is told at once, so running desktop apps show their update pop-up without waiting for their next check.
 */
@Service
public class AppUpdateWatcher {
    private static final Logger log = LoggerFactory.getLogger(AppUpdateWatcher.class);
    private final Path manifest;
    private final Hub hub;
    private final ObjectMapper json = new ObjectMapper();
    private String last;
    private volatile JsonNode current;

    /** The release list as last read from downloads/manifest.json (null when none). */
    public JsonNode manifest() { return current; }

    public AppUpdateWatcher(@Value("${urdms.web-root:}") String webRoot, Hub hub) {
        this.manifest = webRoot == null || webRoot.isBlank() ? null : Path.of(webRoot).resolve("downloads/manifest.json");
        this.hub = hub;
    }

    @Scheduled(fixedDelay = 30_000, initialDelay = 10_000)
    public void check() {
        if (manifest == null || !Files.isRegularFile(manifest)) return;
        try {
            JsonNode n = json.readTree(Files.readString(manifest));
            current = n;
            String id = n.path("version").asText() + "+" + n.path("build").asText() + "@" + n.path("publishedAt").asText();
            if (last != null && !last.equals(id)) {
                log.info("New release on the site: {} - telling connected consoles", id);
                hub.appUpdateAvailable(n);
            }
            last = id;
        } catch (Exception e) {
            log.debug("manifest not readable yet: {}", e.toString());
        }
    }
}
