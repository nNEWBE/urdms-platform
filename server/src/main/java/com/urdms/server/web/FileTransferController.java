package com.urdms.server.web;

import com.urdms.server.domain.CommandRecord;
import com.urdms.server.domain.Device;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.security.UserPrincipal;
import com.urdms.server.service.*;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.core.io.FileSystemResource;
import org.springframework.core.io.Resource;
import org.springframework.http.*;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.web.server.ResponseStatusException;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Map;

/**
 * Staged HTTP file transfers so remote uploads/downloads move cleanly without blowing WebSocket frame limits.
 */
@RestController
public class FileTransferController {
    record PullRequest(String path) {}

    private final FileTransferService transfers;
    private final CommandService commands;
    private final DeviceRepository devices;
    private final AuditService audit;

    public FileTransferController(FileTransferService transfers, CommandService commands,
                                  DeviceRepository devices, AuditService audit) {
        this.transfers = transfers;
        this.commands = commands;
        this.devices = devices;
        this.audit = audit;
    }

    /** Console -> Server -> Device remote upload. */
    @PostMapping("/api/devices/{id}/files/upload")
    @PreAuthorize("hasAnyRole('ADMIN','OPERATOR')")
    public CommandRecord uploadToDevice(@PathVariable long id,
                                        @RequestPart("file") MultipartFile file,
                                        @RequestParam("dir") String dir,
                                        @RequestParam(value = "filename", required = false) String filename,
                                        @AuthenticationPrincipal UserPrincipal user) throws IOException {
        if (file.isEmpty()) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Uploaded file is empty");
        if (dir == null || dir.isBlank()) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Target directory is required");
        if (file.getSize() > FileTransferService.MAX_TRANSFER_BYTES) {
            throw new ResponseStatusException(HttpStatus.PAYLOAD_TOO_LARGE, "File exceeds 100 MB limit");
        }
        String cleanName = FileTransferService.sanitizeName(
                filename != null && !filename.isBlank() ? filename : file.getOriginalFilename());
        FileTransferService.Transfer staged;
        try (InputStream in = file.getInputStream()) {
            staged = transfers.stageUpload(id, cleanName, in);
        }
        try {
            CommandRecord r = commands.dispatch(id, "upload_file", Map.of(
                    "transferId", staged.id,
                    "targetDir", dir.trim(),
                    "filename", staged.filename,
                    "size", staged.size,
                    "sha256", staged.sha256), user);
            return commands.await(r.id, 120);
        } finally {
            transfers.remove(staged.id);
        }
    }

    /** Console triggers agent pull_file -> Server stages -> Console downloads from /api/files/transfers/{transferId}. */
    @PostMapping("/api/devices/{id}/files/download")
    @PreAuthorize("hasAnyRole('ADMIN','OPERATOR')")
    public Map<String, Object> requestDownload(@PathVariable long id,
                                               @RequestBody PullRequest req,
                                               @AuthenticationPrincipal UserPrincipal user) {
        if (req == null || req.path() == null || req.path().isBlank()) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "path is required");
        }
        FileTransferService.Transfer slot = transfers.createDownloadSlot(id);
        CommandRecord r = commands.dispatch(id, "pull_file", Map.of(
                "transferId", slot.id,
                "path", req.path().trim()), user);
        CommandRecord done = commands.await(r.id, 120);
        if (!"OK".equals(done.status) || !slot.ready || !Files.exists(slot.file)) {
            transfers.remove(slot.id);
            throw new ResponseStatusException(HttpStatus.BAD_GATEWAY,
                    done.output != null && !done.output.isBlank() ? done.output : "Remote file transfer failed");
        }
        return Map.of(
                "transferId", slot.id,
                "name", slot.filename,
                "size", slot.size,
                "sha256", slot.sha256 == null ? "" : slot.sha256);
    }

    /** Console fetches a completed download transfer (JWT authenticated). */
    @GetMapping("/api/files/transfers/{transferId}")
    @PreAuthorize("hasAnyRole('ADMIN','OPERATOR')")
    public ResponseEntity<Resource> consoleDownload(@PathVariable String transferId) {
        FileTransferService.Transfer t = transfers.get(transferId);
        if (t == null || t.direction != FileTransferService.Direction.DOWNLOAD || !t.ready || !Files.exists(t.file)) {
            throw new ResponseStatusException(HttpStatus.NOT_FOUND, "Transfer not found or expired");
        }
        ContentDisposition cd = ContentDisposition.attachment()
                .filename(t.filename, StandardCharsets.UTF_8)
                .build();
        return ResponseEntity.ok()
                .contentType(MediaType.APPLICATION_OCTET_STREAM)
                .header(HttpHeaders.CONTENT_DISPOSITION, cd.toString())
                .contentLength(t.size)
                .body(new FileSystemResource(t.file));
    }

    /** Agent downloads a staged upload file (device token authenticated). */
    @GetMapping("/api/agents/transfers/{transferId}")
    public ResponseEntity<Resource> agentFetchUpload(@PathVariable String transferId,
                                                     @RequestParam(value = "token", required = false) String qToken,
                                                     HttpServletRequest req) {
        Device d = authenticateDevice(qToken, req);
        FileTransferService.Transfer t = transfers.get(transferId);
        if (t == null || t.deviceId != d.id || t.direction != FileTransferService.Direction.UPLOAD || !t.ready || !Files.exists(t.file)) {
            throw new ResponseStatusException(HttpStatus.NOT_FOUND, "Transfer not found");
        }
        audit.log("device:" + d.id, "AGENT_FILE_PULL", t.filename, t.sha256);
        return ResponseEntity.ok()
                .contentType(MediaType.APPLICATION_OCTET_STREAM)
                .contentLength(t.size)
                .body(new FileSystemResource(t.file));
    }

    /** Agent uploads a requested remote file to the server staging slot (device token authenticated). */
    @PostMapping("/api/agents/transfers/{transferId}")
    public Map<String, Object> agentPushDownload(@PathVariable String transferId,
                                                   @RequestParam(value = "token", required = false) String qToken,
                                                   @RequestParam(value = "name", required = false) String name,
                                                   HttpServletRequest req) throws IOException {
        Device d = authenticateDevice(qToken, req);
        String rawName = name != null && !name.isBlank() ? name : req.getHeader("X-Filename");
        FileTransferService.Transfer updated;
        try (InputStream in = req.getInputStream()) {
            updated = transfers.completeDownload(transferId, d.id, rawName, in);
        } catch (IllegalArgumentException e) {
            throw new ResponseStatusException(HttpStatus.PAYLOAD_TOO_LARGE, e.getMessage());
        }
        if (updated == null) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "Transfer slot not found");
        audit.log("device:" + d.id, "AGENT_FILE_PUSH", updated.filename, String.valueOf(updated.size));
        return Map.of("transferId", updated.id, "name", updated.filename, "size", updated.size, "sha256", updated.sha256);
    }

    private Device authenticateDevice(String qToken, HttpServletRequest req) {
        String token = qToken;
        if (token == null || token.isBlank()) {
            String auth = req.getHeader("Authorization");
            if (auth != null && auth.startsWith("Bearer ")) token = auth.substring(7).trim();
        }
        if (token == null || token.isBlank()) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Missing device token");
        }
        return devices.findByTokenHash(Tokens.sha256(token))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Invalid device token"));
    }
}
