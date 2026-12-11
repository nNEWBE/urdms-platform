package com.urdms.server.web;

import com.fasterxml.jackson.databind.JsonNode;
import com.urdms.server.domain.*;
import com.urdms.server.security.Current;
import com.urdms.server.service.AuditService;
import com.urdms.server.service.SoftwareService;
import com.urdms.server.service.Tokens;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.core.io.FileSystemResource;
import org.springframework.core.io.Resource;
import org.springframework.http.*;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.web.server.ResponseStatusException;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;

/** Installer packages, app icons, category overrides, and the agent side of elevated jobs. Admin-only and audited. */
@RestController
public class SoftwareController {
    private static final Set<String> KINDS = Set.of("auto", "msi", "inno", "nsis", "installshield", "wix", "custom");
    public static final List<String> CATEGORIES = List.of("Games", "Development", "Office", "Browsers", "Media", "Utilities", "System", "Other");

    private final SoftwareService software;
    private final InstallerPackageRepository packages;
    private final AppTagRepository tags;
    private final DeviceRepository devices;
    private final AuditService audit;

    public SoftwareController(SoftwareService software, InstallerPackageRepository packages, AppTagRepository tags, DeviceRepository devices, AuditService audit) {
        this.software = software; this.packages = packages; this.tags = tags; this.devices = devices; this.audit = audit;
    }

    // ---------------------------------------------------------------- packages (console)

    @GetMapping("/api/software/packages")
    @PreAuthorize("hasRole('ADMIN')")
    public List<InstallerPackage> list() { return packages.findAll(); }

    @PostMapping("/api/software/packages")
    @PreAuthorize("hasRole('ADMIN')")
    public InstallerPackage upload(@RequestPart("file") MultipartFile file, @RequestParam("name") String name,
                                   @RequestParam(value = "kind", defaultValue = "auto") String kind,
                                   @RequestParam(value = "silentArgs", required = false) String silentArgs) throws IOException {
        String fn = file.getOriginalFilename() == null ? "" : Path.of(file.getOriginalFilename().replace('\\', '/')).getFileName().toString();
        String low = fn.toLowerCase(Locale.ROOT);
        if (file.isEmpty() || !(low.endsWith(".exe") || low.endsWith(".msi")) || !fn.matches("[A-Za-z0-9 ._()+\\-]{1,120}"))
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Upload an .exe or .msi file (simple file name, no special characters)");
        String k = kind.toLowerCase(Locale.ROOT);
        if (!KINDS.contains(k)) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Unknown installer kind");
        if (low.endsWith(".msi")) k = "msi";
        if (silentArgs != null && (silentArgs.length() > 400 || silentArgs.matches(".*[&|<>^%\\r\\n].*")))
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Silent arguments may not contain & | < > ^ % or line breaks");
        if (name.isBlank() || name.length() > 100) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "A name is required");
        try (InputStream in = file.getInputStream()) {
            return software.savePackage(name.trim(), fn, k, silentArgs == null ? "" : silentArgs.trim(), in, Current.name());
        }
    }

    @DeleteMapping("/api/software/packages/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, String> delete(@PathVariable String id) {
        packages.findById(id).ifPresent(p -> software.deletePackage(p, Current.name()));
        return Map.of("status", "ok");
    }

    // ---------------------------------------------------------------- tags & icons (console)

    @GetMapping("/api/software/tags")
    public Map<String, Object> tags() {
        Map<String, String> m = new TreeMap<>();
        tags.findAll().forEach(t -> m.put(t.appName, t.category));
        return Map.of("categories", CATEGORIES, "tags", m);
    }

    record TagReq(String name, String category) {}

    @PutMapping("/api/software/tags")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, String> setTag(@RequestBody TagReq r) {
        if (r.name() == null || r.name().isBlank() || r.name().length() > 300) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "name required");
        String key = r.name().trim().toLowerCase(Locale.ROOT);
        if (r.category() == null || r.category().isBlank()) {
            tags.findByAppName(key).ifPresent(tags::delete);
            audit.log(Current.name(), "APP_TAG_CLEARED", r.name(), null);
        } else {
            if (!CATEGORIES.contains(r.category())) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Unknown category");
            AppTag t = tags.findByAppName(key).orElseGet(AppTag::new);
            t.appName = key;
            t.category = r.category();
            tags.save(t);
            audit.log(Current.name(), "APP_TAG_SET", r.name(), r.category());
        }
        return Map.of("status", "ok");
    }

    @GetMapping("/api/software/icons/{key}")
    public ResponseEntity<Resource> icon(@PathVariable String key) {
        Path f = software.iconFile(key);
        if (!Files.exists(f)) return ResponseEntity.notFound().build();
        return ResponseEntity.ok().contentType(MediaType.IMAGE_PNG).cacheControl(CacheControl.maxAge(java.time.Duration.ofDays(7)).cachePublic())
                .body(new FileSystemResource(f));
    }

    // ---------------------------------------------------------------- agent side (device token)

    record CheckReq(List<String> keys) {}
    record IconsReq(Map<String, String> icons) {}

    @PostMapping("/api/agents/software/icons/check")
    public Map<String, Object> iconCheck(@RequestParam("token") String token, @RequestBody CheckReq r) {
        device(token);
        return Map.of("missing", software.missingIcons(r.keys() == null ? List.of() : r.keys().stream().limit(2000).toList()));
    }

    @PostMapping("/api/agents/software/icons")
    public Map<String, Object> iconUpload(@RequestParam("token") String token, @RequestBody IconsReq r) throws IOException {
        device(token);
        int n = 0;
        if (r.icons() != null) for (Map.Entry<String, String> e : r.icons().entrySet()) {
            try { software.saveIcon(e.getKey(), Base64.getDecoder().decode(e.getValue())); n++; } catch (IllegalArgumentException ignored) { }
        }
        return Map.of("saved", n);
    }

    @GetMapping("/api/agents/software/packages/{id}/file")
    public ResponseEntity<Resource> packageFile(@PathVariable String id, @RequestParam("token") String token) {
        Device d = device(token);
        Path f = software.packageFile(id);
        if (!Files.exists(f) || !packages.existsById(id)) throw new ResponseStatusException(HttpStatus.NOT_FOUND);
        audit.log("device:" + d.id, "PACKAGE_DOWNLOADED", id, null);
        try {
            return ResponseEntity.ok().contentType(MediaType.APPLICATION_OCTET_STREAM).contentLength(Files.size(f)).body(new FileSystemResource(f));
        } catch (IOException e) { throw new ResponseStatusException(HttpStatus.INTERNAL_SERVER_ERROR); }
    }

    @PostMapping("/api/agents/software/jobs/{id}/delegate")
    public Map<String, String> delegate(@PathVariable String id, @RequestParam("token") String token) {
        software.delegate(id, device(token).id);
        return Map.of("status", "ok");
    }

    @GetMapping("/api/agents/software/jobs/next")
    public ResponseEntity<Map<String, Object>> next(@RequestParam("token") String token) {
        Map<String, Object> job = software.claimNext(device(token).id);
        return job == null ? ResponseEntity.noContent().build() : ResponseEntity.ok(job);
    }

    record ResultReq(boolean ok, JsonNode output) {}

    @PostMapping("/api/agents/software/jobs/{id}/result")
    public Map<String, String> result(@PathVariable String id, @RequestParam("token") String token, @RequestBody ResultReq r) {
        software.complete(id, device(token).id, r.ok(), r.output());
        return Map.of("status", "ok");
    }

    private Device device(String token) {
        if (token == null || token.isBlank()) throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Missing device token");
        return devices.findByTokenHash(Tokens.sha256(token)).orElseThrow(() -> new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Invalid device token"));
    }
}
