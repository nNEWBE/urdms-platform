package com.urdms.server.service;

import jakarta.annotation.PreDestroy;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.time.Duration;
import java.time.Instant;
import java.util.HexFormat;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Short-lived staging area for remote file transfers between consoles and agents.
 * Transfers are bound to a single deviceId and expire automatically.
 */
@Service
public class FileTransferService {
    public enum Direction { UPLOAD, DOWNLOAD }

    public static final class Transfer {
        public final String id;
        public final long deviceId;
        public final Direction direction;
        public final Path file;
        public volatile String filename;
        public volatile String sha256;
        public volatile long size;
        public volatile boolean ready;
        public final Instant expiresAt;

        Transfer(String id, long deviceId, Direction direction, Path file, String filename,
                 String sha256, long size, boolean ready, Instant expiresAt) {
            this.id = id;
            this.deviceId = deviceId;
            this.direction = direction;
            this.file = file;
            this.filename = filename;
            this.sha256 = sha256;
            this.size = size;
            this.ready = ready;
            this.expiresAt = expiresAt;
        }
    }

    public static final long MAX_TRANSFER_BYTES = 100L * 1024 * 1024;
    private static final Duration TTL = Duration.ofMinutes(15);

    private final Path root;
    private final Map<String, Transfer> transfers = new ConcurrentHashMap<>();

    public FileTransferService() throws IOException {
        this.root = Path.of(System.getProperty("java.io.tmpdir"), "urdms-transfers");
        Files.createDirectories(this.root);
    }

    public Transfer stageUpload(long deviceId, String filename, InputStream in) throws IOException {
        String id = UUID.randomUUID().toString();
        Path file = root.resolve(id + ".bin");
        DigestResult digest = copyWithSha256(in, file);
        if (digest.size > MAX_TRANSFER_BYTES) {
            Files.deleteIfExists(file);
            throw new IllegalArgumentException("File exceeds 100 MB transfer limit");
        }
        Transfer t = new Transfer(id, deviceId, Direction.UPLOAD, file, sanitizeName(filename),
                digest.sha256, digest.size, true, Instant.now().plus(TTL));
        transfers.put(id, t);
        return t;
    }

    public Transfer createDownloadSlot(long deviceId) {
        String id = UUID.randomUUID().toString();
        Path file = root.resolve(id + ".bin");
        Transfer t = new Transfer(id, deviceId, Direction.DOWNLOAD, file, "download.bin",
                null, 0L, false, Instant.now().plus(TTL));
        transfers.put(id, t);
        return t;
    }

    public Transfer completeDownload(String id, long deviceId, String filename, InputStream in) throws IOException {
        Transfer t = transfers.get(id);
        if (t == null || t.deviceId != deviceId || t.direction != Direction.DOWNLOAD) return null;
        DigestResult digest = copyWithSha256(in, t.file);
        if (digest.size > MAX_TRANSFER_BYTES) {
            Files.deleteIfExists(t.file);
            throw new IllegalArgumentException("File exceeds 100 MB transfer limit");
        }
        t.filename = sanitizeName(filename);
        t.sha256 = digest.sha256;
        t.size = digest.size;
        t.ready = true;
        return t;
    }

    public Transfer get(String id) {
        Transfer t = transfers.get(id);
        if (t == null) return null;
        if (t.expiresAt.isBefore(Instant.now())) {
            remove(id);
            return null;
        }
        return t;
    }

    public void remove(String id) {
        Transfer t = transfers.remove(id);
        if (t != null) {
            try { Files.deleteIfExists(t.file); } catch (IOException ignored) { }
        }
    }

    @Scheduled(fixedDelay = 60_000)
    public void cleanupExpired() {
        Instant now = Instant.now();
        for (Map.Entry<String, Transfer> e : transfers.entrySet()) {
            if (e.getValue().expiresAt.isBefore(now)) {
                remove(e.getKey());
            }
        }
    }

    @PreDestroy
    public void destroy() {
        transfers.keySet().forEach(this::remove);
    }

    public static String sanitizeName(String raw) {
        if (raw == null || raw.isBlank()) return "file.bin";
        String base = raw.replace('\\', '/');
        int idx = base.lastIndexOf('/');
        if (idx >= 0) base = base.substring(idx + 1);
        base = base.replaceAll("[\\r\\n\"\\\\/\\x00]", "_").trim();
        if (base.isEmpty() || ".".equals(base) || "..".equals(base)) return "file.bin";
        return base.length() > 180 ? base.substring(0, 180) : base;
    }

    private record DigestResult(String sha256, long size) {}

    private static DigestResult copyWithSha256(InputStream in, Path target) throws IOException {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            long size;
            try (DigestInputStream din = new DigestInputStream(in, md)) {
                size = Files.copy(din, target, StandardCopyOption.REPLACE_EXISTING);
            }
            return new DigestResult(HexFormat.of().formatHex(md.digest()), size);
        } catch (IOException e) {
            throw e;
        } catch (Exception e) {
            throw new IOException(e);
        }
    }
}
