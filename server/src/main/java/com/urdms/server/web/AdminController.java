package com.urdms.server.web;

import com.urdms.server.domain.*;
import com.urdms.server.security.Current;
import com.urdms.server.service.AuditService;
import com.urdms.server.ws.Hub;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import org.springframework.http.HttpStatus;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.time.Instant;
import java.util.*;

/** Catalog, blocklist, software requests, users, audit log and reports. */
@RestController
@RequestMapping("/api")
@Validated
public class AdminController {
    record CatalogReq(@NotBlank String name, String wingetId, String category,
                      String platform, String packageName, String apkUrl) {}
    record BlockReq(@NotBlank String pattern, String label) {}
    record RequestUpdate(String status, String reply) {}
    record UserReq(@NotBlank @Size(min = 3, max = 64) String username, @NotBlank @Size(min = 8, max = 128) String password, Role role) {}

    private static final Set<String> REQUEST_STATUSES = Set.of("PENDING", "APPROVED", "REJECTED", "COMPLETED");

    private final CatalogItemRepository catalog;
    private final BlockedAppRepository blocked;
    private final SoftwareRequestRepository requests;
    private final UserAccountRepository users;
    private final AuditEntryRepository auditRepo;
    private final DeviceRepository devices;
    private final CommandRecordRepository commands;
    private final PasswordEncoder encoder;
    private final AuditService audit;
    private final Hub hub;

    public AdminController(CatalogItemRepository catalog, BlockedAppRepository blocked, SoftwareRequestRepository requests,
                           UserAccountRepository users, AuditEntryRepository auditRepo, DeviceRepository devices,
                           CommandRecordRepository commands, PasswordEncoder encoder, AuditService audit, Hub hub) {
        this.catalog = catalog; this.blocked = blocked; this.requests = requests; this.users = users;
        this.auditRepo = auditRepo; this.devices = devices; this.commands = commands;
        this.encoder = encoder; this.audit = audit; this.hub = hub;
    }

    // ---------------------------------------------------------------- catalog

    @GetMapping("/catalog")
    public List<CatalogItem> catalog() { return catalog.findAll(); }

    @PostMapping("/catalog")
    @PreAuthorize("hasRole('ADMIN')")
    public CatalogItem addCatalog(@RequestBody @Validated CatalogReq r) {
        String plat = r.platform() == null || r.platform().isBlank()
                ? "windows" : r.platform().trim().toLowerCase(Locale.ROOT);
        if (!Set.of("windows", "android").contains(plat)) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "platform must be windows or android");
        }
        CatalogItem c = new CatalogItem();
        c.name = r.name().trim();
        c.platform = plat;
        c.category = r.category() == null || r.category().isBlank() ? "Other" : r.category().trim();
        if ("android".equals(plat)) {
            String pkg = r.packageName() == null ? "" : r.packageName().trim();
            if (!pkg.matches("[A-Za-z0-9._]{2,255}")) {
                throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Invalid Android packageName");
            }
            c.packageName = pkg;
            if (r.apkUrl() != null && !r.apkUrl().isBlank()) {
                String url = r.apkUrl().trim();
                if (url.length() > 1000 || (!url.startsWith("http://") && !url.startsWith("https://"))) {
                    throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "apkUrl must be an http(s) URL");
                }
                c.apkUrl = url;
            }
            catalog.save(c);
            audit.log(Current.name(), "CATALOG_ADD", c.name, c.packageName);
        } else {
            String wid = r.wingetId() == null ? "" : r.wingetId().trim();
            if (!wid.matches("[A-Za-z0-9][A-Za-z0-9._+-]{1,127}")) {
                throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Invalid winget id");
            }
            c.wingetId = wid;
            catalog.save(c);
            audit.log(Current.name(), "CATALOG_ADD", c.name, c.wingetId);
        }
        return c;
    }

    @DeleteMapping("/catalog/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, String> delCatalog(@PathVariable long id) {
        catalog.findById(id).ifPresent(c -> { catalog.delete(c); audit.log(Current.name(), "CATALOG_REMOVE", c.name, c.wingetId); });
        return Map.of("status", "ok");
    }

    // ---------------------------------------------------------------- blocklist

    @GetMapping("/blocklist")
    public List<BlockedApp> blocklist() { return blocked.findAll(); }

    @PostMapping("/blocklist")
    @PreAuthorize("hasRole('ADMIN')")
    public BlockedApp addBlock(@RequestBody @Validated BlockReq r) {
        BlockedApp b = new BlockedApp();
        b.pattern = r.pattern().trim().toLowerCase(Locale.ROOT);
        b.label = r.label() == null || r.label().isBlank() ? r.pattern().trim() : r.label().trim();
        blocked.save(b);
        hub.refreshBlocklist();
        audit.log(Current.name(), "BLOCKLIST_ADD", b.label, b.pattern);
        return b;
    }

    @DeleteMapping("/blocklist/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, String> delBlock(@PathVariable long id) {
        blocked.findById(id).ifPresent(b -> { blocked.delete(b); audit.log(Current.name(), "BLOCKLIST_REMOVE", b.label, b.pattern); });
        hub.refreshBlocklist();
        return Map.of("status", "ok");
    }

    // ---------------------------------------------------------------- software requests

    @GetMapping("/requests")
    public List<SoftwareRequest> requests(@RequestParam(required = false) String status, @RequestParam(required = false) String q) {
        String query = q == null ? "" : q.toLowerCase(Locale.ROOT).trim();
        return requests.findAllByOrderByIdDesc().stream()
                .filter(r -> status == null || status.isBlank() || status.equalsIgnoreCase(r.status))
                .filter(r -> query.isEmpty()
                        || contains(r.software, query) || contains(r.deviceName, query)
                        || contains(r.studentId, query) || String.valueOf(r.deviceId).equals(query))
                .toList();
    }

    @PutMapping("/requests/{id}")
    @PreAuthorize("hasRole('OPERATOR')")
    public SoftwareRequest updateRequest(@PathVariable long id, @RequestBody RequestUpdate u) {
        SoftwareRequest r = requests.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        if (u.status() != null) {
            String s = u.status().toUpperCase(Locale.ROOT);
            if (!REQUEST_STATUSES.contains(s)) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Invalid status");
            r.status = s;
        }
        if (u.reply() != null) r.reply = u.reply().length() > 2000 ? u.reply().substring(0, 2000) : u.reply();
        r.handledBy = Current.name();
        r.updatedAt = Instant.now();
        requests.save(r);
        audit.log(Current.name(), "REQUEST_" + r.status, r.deviceName, "#" + r.id + " " + r.software
                + (r.reply == null ? "" : " reply: " + r.reply));
        hub.requestUpdated(r);
        return r;
    }

    // ---------------------------------------------------------------- users

    @GetMapping("/users")
    @PreAuthorize("hasRole('ADMIN')")
    public List<UserAccount> users() { return users.findAll(); }

    @PostMapping("/users")
    @PreAuthorize("hasRole('ADMIN')")
    public UserAccount addUser(@RequestBody @Validated UserReq r) {
        if (users.findByUsername(r.username().trim()).isPresent())
            throw new ResponseStatusException(HttpStatus.CONFLICT, "Username already exists");
        UserAccount u = new UserAccount();
        u.username = r.username().trim();
        u.passwordHash = encoder.encode(r.password());
        u.role = r.role() == null ? Role.VIEWER : r.role();
        users.save(u);
        audit.log(Current.name(), "USER_CREATED", u.username, u.role.name());
        return u;
    }

    @DeleteMapping("/users/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, String> delUser(@PathVariable long id) {
        UserAccount u = users.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        if (u.username.equals(Current.name())) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "You cannot delete yourself");
        users.delete(u);
        audit.log(Current.name(), "USER_DELETED", u.username, null);
        return Map.of("status", "ok");
    }

    // ---------------------------------------------------------------- audit & reports

    @GetMapping("/audit")
    @PreAuthorize("hasRole('ADMIN')")
    public List<AuditEntry> audit() { return auditRepo.findTop500ByOrderByIdDesc(); }

    @GetMapping("/reports/summary")
    public Map<String, Object> summary() {
        List<Device> all = devices.findAll();
        long online = all.stream().filter(d -> hub.isOnline(d.id)).count();
        long alerts = all.stream().filter(d -> hub.live(d.id).alert != null).count();
        Map<String, Long> byStatus = new TreeMap<>();
        requests.findAll().forEach(r -> byStatus.merge(r.status, 1L, Long::sum));
        Map<String, Long> appUsage = new TreeMap<>();
        all.forEach(d -> {
            String app = hub.live(d.id).foregroundApp;
            if (app != null && hub.isOnline(d.id)) appUsage.merge(app, 1L, Long::sum);
        });
        return Map.of("devices", all.size(), "online", online, "alerts", alerts,
                "requestsByStatus", byStatus, "foregroundApps", appUsage, "commands", commands.count());
    }

    @GetMapping("/ice")
    public Map<String, Object> ice() { return Map.of("iceServers", hub.iceServers()); }

    private static boolean contains(String s, String q) { return s != null && s.toLowerCase(Locale.ROOT).contains(q); }
}
