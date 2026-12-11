package com.urdms.server.web;

import com.urdms.server.domain.Device;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.security.UserPrincipal;
import com.urdms.server.service.AgentReleaseService;
import com.urdms.server.service.AuditService;
import com.urdms.server.service.Tokens;
import org.springframework.core.io.FileSystemResource;
import org.springframework.core.io.Resource;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.web.server.ResponseStatusException;

import java.io.IOException;
import java.util.Map;

/**
 * Publishing and distributing the agent build.
 *
 * The console uploads the agent it ships with, and lab PCs download it when an admin pushes an
 * update. Agents have no login, so their download is authenticated with the device token they
 * already use for the WebSocket, under /api/agents/** which is open to unauthenticated routes.
 */
@RestController
public class AgentReleaseController {
    private static final long MAX_UPLOAD = 128L * 1024 * 1024;

    private final AgentReleaseService releases;
    private final DeviceRepository devices;
    private final AuditService audit;

    public AgentReleaseController(AgentReleaseService releases, DeviceRepository devices, AuditService audit) {
        this.releases = releases;
        this.devices = devices;
        this.audit = audit;
    }

    /** What the lab PCs should be running. Empty object when nothing has been published. */
    @GetMapping("/api/agent-release")
    @PreAuthorize("hasAnyRole('ADMIN','OPERATOR')")
    public Map<String, Object> current() {
        return releases.info();
    }

    @PostMapping("/api/agent-release")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> publish(@RequestPart("file") MultipartFile file,
                                       @RequestParam(value = "version", required = false) String version,
                                       @AuthenticationPrincipal UserPrincipal user) throws IOException {
        if (file.isEmpty()) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "No file uploaded");
        if (file.getSize() > MAX_UPLOAD) throw new ResponseStatusException(HttpStatus.PAYLOAD_TOO_LARGE, "Agent build is too large");
        byte[] bytes = file.getBytes();
        if (!looksLikeJar(bytes)) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "That file is not a jar");

        Map<String, Object> info = releases.publish(bytes, version, user.username());
        audit.log(user.username(), "AGENT_RELEASE_PUBLISH", "agent",
                info.get("version") + " sha256=" + info.get("sha256"));
        return info;
    }

    /** Agent release metadata. Authenticated by device token so SYSTEM updater can verify expected SHA-256. */
    @GetMapping("/api/agents/release")
    public Map<String, Object> releaseForAgent(
            @RequestHeader(value = "Authorization", required = false) String authHeader,
            @RequestParam(value = "token", required = false) String queryToken) {
        String token = queryToken;
        if ((token == null || token.isBlank()) && authHeader != null && authHeader.regionMatches(true, 0, "Bearer ", 0, 7)) {
            token = authHeader.substring(7).trim();
        }
        if (token == null || token.isBlank()) throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Missing device token");
        devices.findByTokenHash(Tokens.sha256(token.trim()))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Invalid device token"));
        return releases.info();
    }

    /** Agent download. Authenticated by device token, not by a login. */
    @GetMapping("/api/agents/release/jar")
    public ResponseEntity<Resource> download(@RequestParam("token") String token) {
        Device d = devices.findByTokenHash(Tokens.sha256(token))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Invalid device token"));
        if (!releases.exists()) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "No agent build has been published");
        audit.log("device:" + d.id, "AGENT_RELEASE_DOWNLOAD", String.valueOf(d.id), releases.sha256());
        return ResponseEntity.ok()
                .contentType(MediaType.APPLICATION_OCTET_STREAM)
                .header(HttpHeaders.CONTENT_DISPOSITION, "attachment; filename=\"urdms-agent.jar\"")
                .body(new FileSystemResource(releases.jar()));
    }

    /** Jars are zips: reject anything that is not, so a mistyped upload cannot be pushed to every PC. */
    private static boolean looksLikeJar(byte[] b) {
        return b.length > 4 && b[0] == 'P' && b[1] == 'K' && (b[2] == 3 || b[2] == 5 || b[2] == 7);
    }
}
