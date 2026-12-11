package com.urdms.server.share;

import com.urdms.server.security.UserPrincipal;
import com.urdms.server.service.AuditService;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.core.io.FileSystemResource;
import org.springframework.core.io.Resource;
import org.springframework.http.*;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import jakarta.servlet.http.HttpServletRequest;
import java.io.IOException;
import java.io.InputStream;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Server-relayed transfers: the fallback when two devices cannot reach each other directly, and the backing for
 * share links. Chunked + resumable upload (any order, parallel), SHA-256 verified, per-user quota, auto-expiry.
 */
@RestController
public class ShareRelayController {
    static final int CHUNK = 1 << 20; // 1 MiB upload chunks
    static final Set<String> RISKY = Set.of("exe", "msi", "bat", "cmd", "scr", "com", "pif", "js", "jse", "vbs", "vbe",
            "wsf", "ps1", "jar", "apk", "dll", "lnk", "hta", "reg", "sh", "dmg");
    private static final SecureRandom RND = new SecureRandom();

    private final ShRelayRepo repo;
    private final ShLogRepo logs;
    private final ShareSettingsService settings;
    private final ShareHub hub;
    private final AuditService audit;
    private final Path dir;
    /** Which 1 MiB chunks of an in-progress upload have arrived. */
    private final Map<String, BitSet> got = new ConcurrentHashMap<>();
    /** Short-lived tickets so a browser can stream a download natively (no auth header on plain links). */
    private final Map<String, Object[]> tickets = new ConcurrentHashMap<>();

    public ShareRelayController(ShRelayRepo repo, ShLogRepo logs, ShareSettingsService settings, ShareHub hub,
                                AuditService audit, @Value("${urdms.share-dir:./data/share}") String dir) throws IOException {
        this.repo = repo; this.logs = logs; this.settings = settings; this.hub = hub; this.audit = audit;
        this.dir = Path.of(dir).toAbsolutePath().normalize().resolve("relay");
        Files.createDirectories(this.dir);
    }

    public record InitReq(String name, Long size, String sha256, String toUser, Boolean link, Integer expiryHours) {}

    static String clean(String n) {
        String s = n == null ? "file" : n.replace('\\', '/');
        s = s.substring(s.lastIndexOf('/') + 1).replaceAll("[\\p{Cntrl}<>:\"|?*]", "_").trim();
        if (s.isEmpty() || s.equals(".") || s.equals("..")) s = "file";
        return s.length() > 150 ? s.substring(s.length() - 150) : s;
    }
    static boolean risky(String n) {
        int i = n.lastIndexOf('.');
        return i >= 0 && RISKY.contains(n.substring(i + 1).toLowerCase());
    }

    private ShRelay mine(String id, UserPrincipal u) {
        ShRelay r = repo.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "File not found or expired"));
        if (!r.owner.equalsIgnoreCase(u.username()) && !u.isStaff()) throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Not your file");
        return r;
    }
    private void requireOn() {
        var s = settings.get();
        if (!s.enabled || !s.relayEnabled) throw new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, "File sharing through the server is switched off by the administrator");
    }
    private long used(String user) {
        long t = 0;
        for (ShRelay r : repo.findByOwnerIgnoreCaseAndStatusNotOrderByCreatedAtDesc(user, "DELETED")) t += r.size;
        return t;
    }
    Path file(ShRelay r) { return dir.resolve(r.id); }

    private Map<String, Object> view(ShRelay r) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("id", r.id); m.put("name", r.name); m.put("size", r.size); m.put("owner", r.owner); m.put("toUser", r.toUser);
        m.put("sha256", r.sha256); m.put("status", r.status); m.put("risky", r.risky); m.put("downloads", r.downloads);
        m.put("createdAt", r.createdAt); m.put("expiresAt", r.expiresAt);
        if (r.publicLink) m.put("linkToken", r.linkToken);
        return m;
    }

    @GetMapping("/api/share/config")
    public Map<String, Object> config(@AuthenticationPrincipal UserPrincipal u) {
        var s = settings.get();
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("enabled", s.enabled); m.put("relayEnabled", s.relayEnabled); m.put("linksEnabled", s.linksEnabled);
        m.put("maxFileMb", s.maxFileMb); m.put("quotaMb", s.quotaMb);
        m.put("defaultExpiryHours", s.defaultExpiryHours); m.put("maxExpiryHours", s.maxExpiryHours);
        m.put("usedBytes", used(u.username())); m.put("chunk", CHUNK);
        return m;
    }

    @PostMapping("/api/share/relay")
    public Map<String, Object> init(@RequestBody InitReq req, @AuthenticationPrincipal UserPrincipal u) throws IOException {
        requireOn();
        var s = settings.get();
        if (req == null || req.size() == null || req.size() < 0) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "size required");
        if (req.size() > s.maxFileMb * 1024 * 1024) throw new ResponseStatusException(HttpStatus.PAYLOAD_TOO_LARGE, "Larger than the " + s.maxFileMb + " MB limit");
        if (used(u.username()) + req.size() > s.quotaMb * 1024 * 1024) throw new ResponseStatusException(HttpStatus.PAYLOAD_TOO_LARGE, "Your server storage quota (" + s.quotaMb + " MB) is full. Delete old shares first.");
        boolean link = Boolean.TRUE.equals(req.link());
        if (link && !s.linksEnabled) throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Share links are switched off");
        if (!link && (req.toUser() == null || req.toUser().isBlank())) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Choose who receives it");
        ShRelay r = new ShRelay();
        r.id = UUID.randomUUID().toString();
        r.owner = u.username();
        r.toUser = link ? null : req.toUser().trim();
        r.name = clean(req.name());
        r.size = req.size();
        r.sha256 = req.sha256() == null || req.sha256().isBlank() ? null : req.sha256().toLowerCase();
        r.risky = risky(r.name);
        r.publicLink = link;
        byte[] b = new byte[18]; RND.nextBytes(b);
        r.linkToken = Base64.getUrlEncoder().withoutPadding().encodeToString(b);
        int hrs = req.expiryHours() == null ? s.defaultExpiryHours : Math.max(1, Math.min(req.expiryHours(), s.maxExpiryHours));
        r.expiresAt = Instant.now().plus(hrs, ChronoUnit.HOURS);
        try (RandomAccessFile f = new RandomAccessFile(file(r).toFile(), "rw")) { f.setLength(r.size); }
        repo.save(r);
        got.put(r.id, new BitSet());
        Map<String, Object> m = view(r);
        m.put("chunk", CHUNK);
        return m;
    }

    /** Raw body = bytes at {@code offset}. Offsets must be multiples of the chunk size; safe to repeat. */
    @PutMapping("/api/share/relay/{id}/chunk")
    public Map<String, Object> chunk(@PathVariable String id, @RequestParam long offset, HttpServletRequest req,
                                     @AuthenticationPrincipal UserPrincipal u) throws IOException {
        ShRelay r = mine(id, u);
        if (!"UPLOADING".equals(r.status)) throw new ResponseStatusException(HttpStatus.CONFLICT, "Upload already finished");
        if (offset < 0 || offset % CHUNK != 0 || offset > r.size) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "bad offset");
        long expect = Math.min(CHUNK, r.size - offset);
        byte[] data = req.getInputStream().readNBytes((int) expect + 1);
        if (data.length != expect) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "chunk must be " + expect + " bytes, got " + data.length);
        try (RandomAccessFile f = new RandomAccessFile(file(r).toFile(), "rw")) {
            f.seek(offset);
            f.write(data);
        }
        BitSet bs = got.computeIfAbsent(r.id, k -> new BitSet());
        synchronized (bs) { bs.set((int) (offset / CHUNK)); return Map.of("have", bs.cardinality()); }
    }

    @GetMapping("/api/share/relay/{id}/status")
    public Map<String, Object> status(@PathVariable String id, @AuthenticationPrincipal UserPrincipal u) {
        ShRelay r = mine(id, u);
        BitSet bs = got.getOrDefault(r.id, new BitSet());
        List<Integer> have = new ArrayList<>();
        synchronized (bs) { for (int i = bs.nextSetBit(0); i >= 0; i = bs.nextSetBit(i + 1)) have.add(i); }
        return Map.of("status", r.status, "have", have, "chunk", CHUNK);
    }

    @PostMapping("/api/share/relay/{id}/complete")
    public Map<String, Object> complete(@PathVariable String id, @AuthenticationPrincipal UserPrincipal u) throws Exception {
        ShRelay r = mine(id, u);
        if ("READY".equals(r.status)) return view(r);
        int total = (int) ((r.size + CHUNK - 1) / CHUNK);
        BitSet bs = got.getOrDefault(r.id, new BitSet());
        synchronized (bs) {
            if (bs.cardinality() < total) throw new ResponseStatusException(HttpStatus.CONFLICT, "Missing chunks: " + (total - bs.cardinality()));
        }
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try (InputStream in = Files.newInputStream(file(r))) {
            byte[] buf = new byte[256 * 1024]; int n;
            while ((n = in.read(buf)) > 0) md.update(buf, 0, n);
        }
        String sum = HexFormat.of().formatHex(md.digest());
        if (r.sha256 != null && !r.sha256.equals(sum)) {
            r.status = "DELETED"; repo.save(r); Files.deleteIfExists(file(r)); got.remove(r.id);
            throw new ResponseStatusException(HttpStatus.UNPROCESSABLE_ENTITY, "Checksum mismatch: the file was damaged in transit. Send it again.");
        }
        r.sha256 = sum; r.status = "READY";
        repo.save(r);
        got.remove(r.id);
        log(r, r.publicLink ? "LINK" : "RELAY");
        audit.log(r.owner, "SHARE_" + (r.publicLink ? "LINK" : "RELAY"), r.name, r.size + " bytes -> " + (r.toUser == null ? "link" : r.toUser));
        if (r.toUser != null) hub.toUser(r.toUser, Map.of("type", "relay_incoming", "file", view(r)));
        return view(r);
    }

    private void log(ShRelay r, String mode) {
        ShLog l = new ShLog();
        l.sender = r.owner; l.receiver = r.toUser == null ? "(link)" : r.toUser; l.name = r.name; l.size = r.size;
        l.mode = mode; l.sha256 = r.sha256; l.risky = r.risky;
        logs.save(l);
    }

    public record P2pLog(String peer, String name, Long size, String sha256, Boolean ok, Boolean sent) {}

    /** Receiver (and sender) report a completed direct transfer so teachers can see what was shared. */
    @PostMapping("/api/share/log")
    public Map<String, Object> p2pLog(@RequestBody P2pLog b, @AuthenticationPrincipal UserPrincipal u) {
        if (b == null || b.name() == null) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "name required");
        // Only the sender logs, so each transfer is recorded once.
        if (!Boolean.TRUE.equals(b.sent())) return Map.of("ok", true);
        ShLog l = new ShLog();
        l.sender = u.username(); l.receiver = b.peer() == null ? "?" : b.peer(); l.name = clean(b.name());
        l.size = b.size() == null ? 0 : b.size(); l.mode = "P2P"; l.ok = !Boolean.FALSE.equals(b.ok()); l.sha256 = b.sha256();
        l.risky = risky(l.name);
        logs.save(l);
        return Map.of("ok", true);
    }

    @GetMapping("/api/share/relay/inbox")
    public List<Map<String, Object>> inbox(@AuthenticationPrincipal UserPrincipal u) {
        return repo.findByToUserIgnoreCaseAndStatusOrderByCreatedAtDesc(u.username(), "READY").stream().map(this::view).toList();
    }

    @GetMapping("/api/share/relay/sent")
    public List<Map<String, Object>> sent(@AuthenticationPrincipal UserPrincipal u) {
        return repo.findByOwnerIgnoreCaseAndStatusNotOrderByCreatedAtDesc(u.username(), "DELETED").stream().map(this::view).toList();
    }

    @DeleteMapping("/api/share/relay/{id}")
    public Map<String, Object> delete(@PathVariable String id, @AuthenticationPrincipal UserPrincipal u) throws IOException {
        ShRelay r = repo.findById(id).orElse(null);
        if (r == null) return Map.of("ok", true);
        boolean allowed = r.owner.equalsIgnoreCase(u.username()) || (r.toUser != null && r.toUser.equalsIgnoreCase(u.username())) || u.isStaff();
        if (!allowed) throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Not yours");
        kill(r);
        return Map.of("ok", true);
    }

    private void kill(ShRelay r) {
        r.status = "DELETED";
        repo.save(r);
        got.remove(r.id);
        try { Files.deleteIfExists(file(r)); } catch (IOException ignored) { }
    }

    /** Authenticated download (owner or recipient or staff). Supports Range for resume. */
    @GetMapping("/api/share/relay/{id}/download")
    public ResponseEntity<Resource> download(@PathVariable String id, @AuthenticationPrincipal UserPrincipal u) {
        ShRelay r = repo.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "File not found or expired"));
        boolean ok = r.owner.equalsIgnoreCase(u.username()) || (r.toUser != null && r.toUser.equalsIgnoreCase(u.username())) || u.isStaff();
        if (!ok) throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Not yours");
        return serve(r, u.username());
    }

    /** A 2-minute ticket for a plain browser download of a big file. */
    @PostMapping("/api/share/relay/{id}/ticket")
    public Map<String, Object> ticket(@PathVariable String id, @AuthenticationPrincipal UserPrincipal u) {
        ShRelay r = repo.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "File not found or expired"));
        boolean ok = r.owner.equalsIgnoreCase(u.username()) || (r.toUser != null && r.toUser.equalsIgnoreCase(u.username())) || u.isStaff();
        if (!ok) throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Not yours");
        byte[] b = new byte[16]; RND.nextBytes(b);
        String t = Base64.getUrlEncoder().withoutPadding().encodeToString(b);
        tickets.put(t, new Object[]{r.id, u.username(), Instant.now().plusSeconds(120)});
        return Map.of("url", "/s/t/" + t);
    }

    private ResponseEntity<Resource> serve(ShRelay r, String who) {
        if (!"READY".equals(r.status) || !Files.exists(file(r)) || (r.expiresAt != null && r.expiresAt.isBefore(Instant.now())))
            throw new ResponseStatusException(HttpStatus.NOT_FOUND, "File not found or expired");
        r.downloads++;
        repo.save(r);
        audit.log(who, "SHARE_DOWNLOAD", r.name, r.owner + " " + r.size + " bytes");
        return ResponseEntity.ok()
                .contentType(MediaType.APPLICATION_OCTET_STREAM)
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.attachment().filename(r.name, StandardCharsets.UTF_8).build().toString())
                .header("X-Content-Type-Options", "nosniff")
                .header("X-File-Sha256", r.sha256 == null ? "" : r.sha256)
                .body(new FileSystemResource(file(r)));
    }

    // ---------------------------------------------------------------- public pages (no login): /s/{token}

    @GetMapping(value = "/s/{token}", produces = MediaType.TEXT_HTML_VALUE)
    public ResponseEntity<String> page(@PathVariable String token) {
        ShRelay r = repo.findByLinkToken(token).filter(x -> x.publicLink && "READY".equals(x.status)
                && x.expiresAt != null && x.expiresAt.isAfter(Instant.now()) && settings.get().linksEnabled && settings.get().enabled).orElse(null);
        String body;
        if (r == null) {
            body = "<h2>Link expired or not found</h2><p>Ask the sender to share the file again.</p>";
        } else {
            String warn = r.risky ? "<p class=w>&#9888; This type of file can run programs. Only open it if you trust the sender.</p>" : "";
            body = "<h2>" + esc(r.name) + "</h2><p>" + human(r.size) + " &middot; shared by " + esc(r.owner)
                    + " &middot; expires " + r.expiresAt.toString().replace('T', ' ').substring(0, 16) + " UTC</p>" + warn
                    + "<p><a class=b href=\"/s/" + token + "/download\">Download</a></p><p class=s>SHA-256 " + (r.sha256 == null ? "" : r.sha256) + "</p>";
        }
        String html = "<!doctype html><meta charset=utf-8><meta name=viewport content=\"width=device-width,initial-scale=1\"><title>URDMS file</title>"
                + "<style>body{font:16px system-ui;background:#0b0d12;color:#e8eaf0;display:grid;place-items:center;min-height:100vh;margin:0}"
                + "main{max-width:460px;padding:32px;background:#151923;border-radius:16px;box-shadow:0 8px 40px #0008}h2{margin:0 0 8px;word-break:break-all}"
                + "p{color:#a8b0c0}.b{display:inline-block;background:#4f8cff;color:#fff;padding:12px 28px;border-radius:10px;text-decoration:none;font-weight:600}"
                + ".w{color:#ffb454}.s{font:11px monospace;word-break:break-all}</style><main>" + body + "</main>";
        return ResponseEntity.status(r == null ? 404 : 200).header("X-Frame-Options", "DENY").body(html);
    }

    @GetMapping("/s/{token}/download")
    public ResponseEntity<Resource> publicDownload(@PathVariable String token) {
        ShRelay r = repo.findByLinkToken(token).filter(x -> x.publicLink && x.expiresAt != null && x.expiresAt.isAfter(Instant.now())
                && settings.get().linksEnabled && settings.get().enabled).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "Link expired"));
        return serve(r, "link:" + r.owner);
    }

    @GetMapping("/s/t/{ticket}")
    public ResponseEntity<Resource> ticketDownload(@PathVariable String ticket) {
        Object[] t = tickets.remove(ticket);
        if (t == null || ((Instant) t[2]).isBefore(Instant.now())) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "Download link expired");
        ShRelay r = repo.findById((String) t[0]).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "File not found"));
        return serve(r, (String) t[1]);
    }

    private static String esc(String s) { return s == null ? "" : s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;"); }
    private static String human(long b) {
        if (b < 1024) return b + " B";
        double v = b; String[] u = {"KB", "MB", "GB", "TB"}; int i = -1;
        do { v /= 1024; i++; } while (v >= 1024 && i < u.length - 1);
        return String.format("%.1f %s", v, u[i]);
    }

    // ---------------------------------------------------------------- admin

    @GetMapping("/api/share/admin/settings")
    @PreAuthorize("hasRole('VIEWER')")
    public ShSettings getSettings() { return settings.get(); }

    @PutMapping("/api/share/admin/settings")
    @PreAuthorize("hasRole('ADMIN')")
    public ShSettings putSettings(@RequestBody ShSettings s, @AuthenticationPrincipal UserPrincipal u) {
        ShSettings r = settings.update(s);
        audit.log(u.username(), "SHARE_SETTINGS", "file sharing", "enabled=" + r.enabled + " relay=" + r.relayEnabled + " links=" + r.linksEnabled
                + " maxFileMb=" + r.maxFileMb + " quotaMb=" + r.quotaMb);
        return r;
    }

    /** Teacher visibility: what was shared, by whom, to whom, with file name/size and mode. */
    @GetMapping("/api/share/admin/log")
    @PreAuthorize("hasRole('VIEWER')")
    public List<ShLog> adminLog() { return logs.findTop300ByOrderByAtDesc(); }

    @GetMapping("/api/share/admin/stats")
    @PreAuthorize("hasRole('VIEWER')")
    public Map<String, Object> stats() {
        long files = 0, bytes = 0;
        for (ShRelay r : repo.findByStatusNot("DELETED")) { files++; bytes += r.size; }
        return Map.of("relayFiles", files, "relayBytes", bytes, "online", hub.onlineCount());
    }

    @DeleteMapping("/api/share/admin/relay/{id}")
    @PreAuthorize("hasAnyRole('ADMIN','OPERATOR')")
    public Map<String, Object> adminDelete(@PathVariable String id) {
        repo.findById(id).ifPresent(this::kill);
        return Map.of("ok", true);
    }

    @GetMapping("/api/share/admin/relay")
    @PreAuthorize("hasRole('VIEWER')")
    public List<Map<String, Object>> adminList() { return repo.findByStatusNot("DELETED").stream().map(this::view).toList(); }

    // ---------------------------------------------------------------- housekeeping

    @Scheduled(fixedDelay = 300_000, initialDelay = 30_000)
    void expire() {
        Instant now = Instant.now();
        repo.findByExpiresAtBeforeAndStatusNot(now, "DELETED").forEach(this::kill);
        repo.findByStatusAndCreatedAtBefore("UPLOADING", now.minus(6, ChronoUnit.HOURS)).forEach(this::kill);
        tickets.entrySet().removeIf(e -> ((Instant) e.getValue()[2]).isBefore(now));
    }
}
