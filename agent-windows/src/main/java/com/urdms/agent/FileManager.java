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
        return listFiles(rawPath, "name", false, 0, DEFAULT_PAGE, true);
    }

    /** Console request: path plus optional sort (name|size|date|type), desc, offset, limit, showHidden. */
    public static Map<String, Object> listFiles(com.fasterxml.jackson.databind.JsonNode a) throws IOException {
        return listFiles(a.path("path").asText(""), a.path("sort").asText("name"), a.path("desc").asBoolean(false),
                a.path("offset").asInt(0), a.path("limit").asInt(DEFAULT_PAGE), a.path("showHidden").asBoolean(true));
    }

    /** Windows long-path form so folders deeper than 260 characters still open. */
    static Path longPath(Path p) {
        String s = p.toString();
        if (s.length() < 240 || s.startsWith("\\\\?\\")) return p;
        if (s.startsWith("\\\\")) return Path.of("\\\\?\\UNC\\" + s.substring(2));
        return Path.of("\\\\?\\" + s);
    }

    private static final int DEFAULT_PAGE = 2000;
    private static final int MAX_PAGE = 5000;

    /** Folders first, then natural order ("file2" before "file10"), case-insensitive. */
    static int naturalCompare(String a, String b) {
        int i = 0, j = 0;
        while (i < a.length() && j < b.length()) {
            char ca = a.charAt(i), cb = b.charAt(j);
            if (Character.isDigit(ca) && Character.isDigit(cb)) {
                int si = i, sj = j;
                while (i < a.length() && Character.isDigit(a.charAt(i))) i++;
                while (j < b.length() && Character.isDigit(b.charAt(j))) j++;
                String na = a.substring(si, i).replaceFirst("^0+(?=.)", ""), nb = b.substring(sj, j).replaceFirst("^0+(?=.)", "");
                if (na.length() != nb.length()) return Integer.compare(na.length(), nb.length());
                int c = na.compareTo(nb);
                if (c != 0) return c;
            } else {
                int c = Character.compare(Character.toLowerCase(ca), Character.toLowerCase(cb));
                if (c != 0) return c;
                i++;
                j++;
            }
        }
        int c = Integer.compare(a.length() - i, b.length() - j);
        return c != 0 ? c : a.compareTo(b);
    }

    public static Map<String, Object> listFiles(String rawPath, String sort, boolean desc, int offset, int limit, boolean showHidden) throws IOException {
        if (rawPath == null || rawPath.isBlank()) return rootsListing();
        Path dir = Path.of(rawPath.trim()).toAbsolutePath().normalize();
        Path real = longPath(dir);
        if (!Files.exists(real)) throw new IllegalArgumentException("Folder does not exist: " + dir);
        if (!Files.isDirectory(real)) throw new IllegalArgumentException("Not a folder: " + dir);

        List<Map<String, Object>> entries = new ArrayList<>();
        int errors = 0, hiddenCount = 0;
        try (DirectoryStream<Path> ds = Files.newDirectoryStream(real)) {
            for (Path p : ds) {
                String name = p.getFileName() != null ? p.getFileName().toString() : p.toString();
                Map<String, Object> row = new LinkedHashMap<>();
                row.put("name", name);
                row.put("path", dir.resolve(name).toString());
                boolean isDir = false;
                long size = 0, mod = 0;
                boolean hidden = false, system = false, ro = false, link = false;
                String err = null;
                try {
                    java.nio.file.attribute.DosFileAttributes at = Files.readAttributes(p, java.nio.file.attribute.DosFileAttributes.class,
                            LinkOption.NOFOLLOW_LINKS);
                    link = at.isSymbolicLink() || at.isOther();
                    isDir = at.isDirectory();
                    if (link) { // junction / symlink: show what it points at when readable
                        try { isDir = Files.isDirectory(p); } catch (Exception ignored) { }
                    }
                    size = isDir ? 0L : at.size();
                    mod = at.lastModifiedTime().toMillis();
                    hidden = at.isHidden();
                    system = at.isSystem();
                    ro = at.isReadOnly();
                } catch (Exception e) {
                    err = e instanceof AccessDeniedException ? "Access denied" : String.valueOf(e.getMessage());
                    errors++;
                    try { isDir = Files.isDirectory(p, LinkOption.NOFOLLOW_LINKS); } catch (Exception ignored) { }
                }
                if (hidden || system) hiddenCount++;
                if (!showHidden && (hidden || system)) continue;
                row.put("isDir", isDir);
                row.put("size", size);
                row.put("modifiedAt", mod);
                row.put("hidden", hidden);
                row.put("system", system);
                row.put("readOnly", ro);
                if (link) row.put("link", true);
                if (err != null) row.put("error", err);
                entries.add(row);
            }
        } catch (AccessDeniedException e) {
            throw new IllegalStateException("Access denied: Windows does not let the agent open " + dir
                    + ". Sign the agent in as an administrator or use the elevated setup to browse system folders.");
        }
        int dirs = 0;
        for (Map<String, Object> e : entries) if (Boolean.TRUE.equals(e.get("isDir"))) dirs++;
        Comparator<Map<String, Object>> by = switch (sort == null ? "name" : sort) {
            case "size" -> Comparator.comparingLong(e -> (Long) e.get("size"));
            case "date" -> Comparator.comparingLong(e -> (Long) e.get("modifiedAt"));
            case "type" -> Comparator.comparing((Map<String, Object> e) -> extOf(String.valueOf(e.get("name")))).thenComparing(naturalCmp());
            default -> naturalCmp();
        };
        if (desc) by = by.reversed();
        Comparator<Map<String, Object>> foldersFirst = Comparator.comparingInt(e -> Boolean.TRUE.equals(e.get("isDir")) ? 0 : 1);
        Comparator<Map<String, Object>> full = foldersFirst.thenComparing(by).thenComparing(naturalCmp());
        entries.sort(full);

        int total = entries.size();
        int off = Math.max(0, Math.min(offset, total));
        int lim = Math.max(1, Math.min(limit <= 0 ? DEFAULT_PAGE : limit, MAX_PAGE));
        int end = Math.min(total, off + lim);
        List<Map<String, Object>> page = new ArrayList<>(entries.subList(off, end));

        Path parent = dir.getParent();
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("path", dir.toString());
        out.put("parent", parent == null ? "" : parent.toString());
        out.put("truncated", end < total);
        out.put("hasMore", end < total);
        out.put("total", total);
        out.put("dirs", dirs);
        out.put("files", total - dirs);
        out.put("offset", off);
        out.put("limit", lim);
        out.put("errors", errors);
        out.put("hiddenCount", hiddenCount);
        out.put("sort", sort == null ? "name" : sort);
        out.put("desc", desc);
        out.put("storageAccessGranted", true);
        out.put("entries", page);
        return out;
    }

    private static Comparator<Map<String, Object>> naturalCmp() {
        return (x, y) -> naturalCompare(String.valueOf(x.get("name")), String.valueOf(y.get("name")));
    }

    private static String extOf(String n) {
        int i = n.lastIndexOf('.');
        return i <= 0 ? "" : n.substring(i + 1).toLowerCase(Locale.ROOT);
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
                    row.put("free", r.getFreeSpace());
                    row.put("modifiedAt", 0L);
                    row.put("drive", true);
                    row.put("ready", r.getTotalSpace() > 0);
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
