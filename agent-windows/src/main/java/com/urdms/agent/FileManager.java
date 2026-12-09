package com.urdms.agent;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.time.Duration;
import java.util.*;
import java.util.stream.Stream;

/**
 * Remote file browser and HTTP-staged transfer helpers for the Windows agent.
 * Uses only explicit, path-validated actions (no shell execution).
 */
public final class FileManager {
    private static final long MAX_BYTES = 100L * 1024 * 1024;
    private static final int MAX_ENTRIES = 500;
    private static final HttpClient HTTP = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(15))
            .build();

    private FileManager() {}

    public static Map<String, Object> listFiles(String rawPath) throws IOException {
        if (rawPath == null || rawPath.isBlank()) {
            return rootsListing();
        }
        Path dir = Path.of(rawPath.trim()).toAbsolutePath().normalize();
        if (!Files.exists(dir)) throw new IllegalArgumentException("Folder does not exist: " + dir);
        if (!Files.isDirectory(dir)) throw new IllegalArgumentException("Not a folder: " + dir);

        List<Map<String, Object>> entries = new ArrayList<>();
        try (DirectoryStream<Path> ds = Files.newDirectoryStream(dir)) {
            for (Path p : ds) {
                try {
                    boolean isDir = Files.isDirectory(p);
                    long size = isDir ? 0L : Files.size(p);
                    long mod = Files.getLastModifiedTime(p).toMillis();
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("name", p.getFileName() != null ? p.getFileName().toString() : p.toString());
                    row.put("path", p.toString());
                    row.put("isDir", isDir);
                    row.put("size", size);
                    row.put("modifiedAt", mod);
                    entries.add(row);
                } catch (Exception ignored) { }
            }
        }
        entries.sort((a, b) -> {
            int da = Boolean.TRUE.equals(a.get("isDir")) ? 0 : 1;
            int db = Boolean.TRUE.equals(b.get("isDir")) ? 0 : 1;
            if (da != db) return Integer.compare(da, db);
            return String.valueOf(a.get("name")).compareToIgnoreCase(String.valueOf(b.get("name")));
        });
        boolean truncated = entries.size() > MAX_ENTRIES;
        if (truncated) entries = entries.subList(0, MAX_ENTRIES);

        Path parent = dir.getParent();
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("path", dir.toString());
        out.put("parent", parent == null ? "" : parent.toString());
        out.put("truncated", truncated);
        out.put("storageAccessGranted", true);
        out.put("entries", entries);
        return out;
    }

    private static Map<String, Object> rootsListing() {
        List<Map<String, Object>> entries = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        String home = System.getProperty("user.home");
        if (home != null && !home.isBlank()) {
            Path hp = Path.of(home);
            for (String sub : List.of("Desktop", "Downloads", "Documents", "")) {
                Path p = (sub.isEmpty() ? hp : hp.resolve(sub)).toAbsolutePath().normalize();
                if (Files.isDirectory(p) && seen.add(p.toString().toLowerCase(Locale.ROOT))) {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("name", sub.isEmpty() ? "User Home (" + p.getFileName() + ")" : sub);
                    row.put("path", p.toString());
                    row.put("isDir", true);
                    row.put("size", 0L);
                    row.put("modifiedAt", 0L);
                    entries.add(row);
                }
            }
        }
        File[] roots = File.listRoots();
        if (roots != null) {
            for (File r : roots) {
                String p = r.getAbsolutePath();
                if (seen.add(p.toLowerCase(Locale.ROOT))) {
                    Map<String, Object> row = new LinkedHashMap<>();
                    row.put("name", p);
                    row.put("path", p);
                    row.put("isDir", true);
                    row.put("size", r.getTotalSpace());
                    row.put("modifiedAt", 0L);
                    entries.add(row);
                }
            }
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("path", "");
        out.put("parent", null);
        out.put("storageAccessGranted", true);
        out.put("entries", entries);
        return out;
    }

    public static Map<String, Object> mkdir(String rawPath) throws IOException {
        Path p = Path.of(rawPath.trim()).toAbsolutePath().normalize();
        Files.createDirectories(p);
        return Map.of("path", p.toString(), "created", true);
    }

    public static String delete(String rawPath) throws IOException {
        Path p = Path.of(rawPath.trim()).toAbsolutePath().normalize();
        if (p.getParent() == null) throw new SecurityException("Refusing to delete drive root: " + p);
        String norm = p.toString().toLowerCase(Locale.ROOT).replace('/', '\\');
        if (norm.equals("c:\\windows") || norm.equals("c:\\program files")
                || norm.equals("c:\\program files (x86)") || norm.equals("c:\\programdata")
                || norm.equals("c:\\users")) {
            throw new SecurityException("Refusing to delete protected system directory: " + p);
        }
        if (!Files.exists(p, LinkOption.NOFOLLOW_LINKS)) {
            throw new IllegalArgumentException("Path does not exist: " + p);
        }
        if (Files.isDirectory(p, LinkOption.NOFOLLOW_LINKS)) {
            try (Stream<Path> walk = Files.walk(p)) {
                List<Path> paths = walk.sorted(Comparator.reverseOrder()).toList();
                for (Path item : paths) Files.delete(item);
            }
        } else {
            Files.delete(p);
        }
        return "Deleted " + p.getFileName();
    }

    public static Map<String, Object> pullFile(AgentConfig cfg, String transferId, String rawPath) throws Exception {
        Path p = Path.of(rawPath.trim()).toAbsolutePath().normalize();
        if (!Files.isRegularFile(p)) throw new IllegalArgumentException("Not a readable file: " + p);
        long size = Files.size(p);
        if (size > MAX_BYTES) throw new IllegalArgumentException("File exceeds 100 MB limit");

        String sha256 = sha256(p);
        String name = p.getFileName().toString();
        String base = cfg.serverUrl.replaceAll("/+$", "");
        String url = base + "/api/agents/transfers/" + URLEncoder.encode(transferId, StandardCharsets.UTF_8)
                + "?token=" + URLEncoder.encode(cfg.token, StandardCharsets.UTF_8)
                + "&name=" + URLEncoder.encode(name, StandardCharsets.UTF_8);

        HttpRequest req = HttpRequest.newBuilder(URI.create(url))
                .timeout(Duration.ofMinutes(2))
                .header("Content-Type", "application/octet-stream")
                .header("X-Filename", name)
                .POST(HttpRequest.BodyPublishers.ofFile(p))
                .build();
        HttpResponse<String> resp = HTTP.send(req, HttpResponse.BodyHandlers.ofString());
        if (resp.statusCode() < 200 || resp.statusCode() >= 300) {
            throw new IllegalStateException("Upload to server failed: HTTP " + resp.statusCode() + " " + resp.body());
        }
        return Map.of("transferId", transferId, "name", name, "size", size, "sha256", sha256);
    }

    public static Map<String, Object> uploadFile(AgentConfig cfg, String transferId, String targetDir,
                                                 String rawFilename, String expectedSha256) throws Exception {
        if (rawFilename == null || rawFilename.isBlank()
                || rawFilename.contains("/") || rawFilename.contains("\\")
                || rawFilename.contains("..") || rawFilename.indexOf('\0') >= 0) {
            throw new IllegalArgumentException("Invalid filename");
        }
        Path dir = Path.of(targetDir.trim()).toAbsolutePath().normalize();
        if (!Files.isDirectory(dir)) throw new IllegalArgumentException("Target directory does not exist: " + dir);

        String base = cfg.serverUrl.replaceAll("/+$", "");
        String url = base + "/api/agents/transfers/" + URLEncoder.encode(transferId, StandardCharsets.UTF_8)
                + "?token=" + URLEncoder.encode(cfg.token, StandardCharsets.UTF_8);

        Path tmp = Files.createTempFile(dir, ".urdms-upload-", ".part");
        try {
            HttpRequest req = HttpRequest.newBuilder(URI.create(url))
                    .timeout(Duration.ofMinutes(2))
                    .GET()
                    .build();
            HttpResponse<Path> resp = HTTP.send(req, HttpResponse.BodyHandlers.ofFile(tmp));
            if (resp.statusCode() < 200 || resp.statusCode() >= 300) {
                throw new IllegalStateException("Download from server failed: HTTP " + resp.statusCode());
            }
            long size = Files.size(tmp);
            String sha = sha256(tmp);
            if (expectedSha256 != null && !expectedSha256.isBlank() && !sha.equalsIgnoreCase(expectedSha256)) {
                throw new SecurityException("SHA-256 checksum mismatch");
            }
            Path dest = dir.resolve(rawFilename.trim()).normalize();
            if (!dest.getParent().equals(dir)) throw new SecurityException("Invalid target path");
            Files.move(tmp, dest, StandardCopyOption.REPLACE_EXISTING);
            return Map.of("path", dest.toString(), "name", rawFilename.trim(), "size", size, "sha256", sha);
        } finally {
            try { Files.deleteIfExists(tmp); } catch (IOException ignored) { }
        }
    }

    private static String sha256(Path p) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try (InputStream in = new DigestInputStream(Files.newInputStream(p), md)) {
            in.transferTo(java.io.OutputStream.nullOutputStream());
        }
        return HexFormat.of().formatHex(md.digest());
    }
}
