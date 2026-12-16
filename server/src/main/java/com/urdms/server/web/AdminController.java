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
    /** platform is optional and must be "windows" when given (older consoles send it). */
    record CatalogReq(@NotBlank String name, String wingetId, String category, String platform) {}
    record BlockReq(@NotBlank String pattern, String label) {}
    record RequestUpdate(String status, String reply) {}
    record UserReq(@NotBlank @Size(min = 3, max = 64) String username, @NotBlank @Size(min = 8, max = 128) String password, Role role) {}
    record UserUpdate(Role role, @Size(min = 8, max = 128) String password) {}
    record AssignReq(java.util.List<Long> deviceIds) {}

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
    private final com.urdms.server.service.AnalyticsService analytics;

    public AdminController(CatalogItemRepository catalog, BlockedAppRepository blocked, SoftwareRequestRepository requests,
                           UserAccountRepository users, AuditEntryRepository auditRepo, DeviceRepository devices,
                           CommandRecordRepository commands, PasswordEncoder encoder, AuditService audit, Hub hub,
                           com.urdms.server.service.AnalyticsService analytics) {
        this.analytics = analytics;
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
        if (r.platform() != null && !r.platform().isBlank() && !"windows".equalsIgnoreCase(r.platform().trim())) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Only Windows (winget) packages are supported");
        }
        String wid = r.wingetId() == null ? "" : r.wingetId().trim();
        if (!wid.matches("[A-Za-z0-9][A-Za-z0-9._+-]{1,127}")) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Invalid winget id");
        }
        CatalogItem c = new CatalogItem();
        c.name = r.name().trim();
        c.category = r.category() == null || r.category().isBlank() ? "Other" : r.category().trim();
        c.wingetId = wid;
        catalog.save(c);
        audit.log(Current.name(), "CATALOG_ADD", c.name, c.wingetId);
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
    @PreAuthorize("hasRole('OPERATOR')")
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
    public List<Map<String, Object>> users() {
        List<Device> all = devices.findAll();
        return users.findAll().stream().map(u -> userView(u, all)).toList();
    }

    @PostMapping("/users")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> addUser(@RequestBody @Validated UserReq r) {
        if (users.findByUsername(r.username().trim()).isPresent())
            throw new ResponseStatusException(HttpStatus.CONFLICT, "Username already exists");
        UserAccount u = new UserAccount();
        u.username = r.username().trim();
        u.passwordHash = encoder.encode(r.password());
        u.role = r.role() == null ? Role.VIEWER : r.role();
        requireSuperAdminFor(u.role);
        users.save(u);
        audit.log(Current.name(), "USER_CREATED", u.username, u.role.name());
        return userView(u, devices.findAll());
    }

    /** Change a role and/or reset the password. Guards against locking everyone out of admin. */
    @PutMapping("/users/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> updateUser(@PathVariable long id, @RequestBody @Validated UserUpdate r) {
        UserAccount u = users.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        // Editing an admin-level account at all (role or password) is reserved for super admins, except your own password.
        if (!u.username.equals(Current.name())) requireSuperAdminFor(u.role);
        if (r.role() != null && r.role() != u.role) {
            requireSuperAdminFor(r.role());
            if (u.role == Role.SUPER_ADMIN && users.findAll().stream().filter(x -> x.role == Role.SUPER_ADMIN).count() <= 1)
                throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "There must be at least one super admin");
            if (u.username.equals(Current.name())) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "You cannot change your own role");
            u.role = r.role();
            if (u.role != Role.USER) clearOwnership(u.username); // only clients own PCs
            audit.log(Current.name(), "USER_ROLE_CHANGED", u.username, u.role.name());
        }
        if (r.password() != null && !r.password().isBlank()) {
            u.passwordHash = encoder.encode(r.password());
            audit.log(Current.name(), "USER_PASSWORD_RESET", u.username, null);
        }
        users.save(u);
        return userView(u, devices.findAll());
    }

    /** Replaces the set of PCs assigned to a client account. */
    @PutMapping("/users/{id}/devices")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> assignDevices(@PathVariable long id, @RequestBody AssignReq r) {
        UserAccount u = users.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        if (u.role != Role.USER) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "PCs can only be assigned to client (user) accounts");
        Set<Long> want = new HashSet<>(r.deviceIds() == null ? List.of() : r.deviceIds());
        for (Device d : devices.findAll()) {
            boolean mine = u.username.equalsIgnoreCase(d.ownerUsername);
            if (want.contains(d.id) && !mine) {
                String prev = d.ownerUsername;
                d.ownerUsername = u.username;
                devices.save(d);
                hub.deviceHiddenFrom(prev, d.id);
                hub.deviceChanged(d);
            } else if (!want.contains(d.id) && mine) {
                d.ownerUsername = null;
                devices.save(d);
                hub.deviceHiddenFrom(u.username, d.id);
                hub.deviceChanged(d);
            }
        }
        audit.log(Current.name(), "USER_DEVICES_ASSIGNED", u.username, want.size() + " PC(s)");
        return userView(u, devices.findAll());
    }

    @DeleteMapping("/users/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, String> delUser(@PathVariable long id) {
        UserAccount u = users.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        if (u.username.equals(Current.name())) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "You cannot delete yourself");
        requireSuperAdminFor(u.role);
        if (u.role == Role.SUPER_ADMIN && users.findAll().stream().filter(x -> x.role == Role.SUPER_ADMIN).count() <= 1)
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "There must be at least one super admin");
        users.delete(u);
        clearOwnership(u.username);
        audit.log(Current.name(), "USER_DELETED", u.username, null);
        return Map.of("status", "ok");
    }

    /** ADMIN and SUPER_ADMIN accounts can only be created, changed or deleted by a super admin. */
    private static void requireSuperAdminFor(Role target) {
        if (target == null || !target.isAdminLevel()) return;
        var me = Current.user();
        if (me == null || !me.atLeast(Role.SUPER_ADMIN))
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Only a super admin can manage admin accounts");
    }

    private void clearOwnership(String username) {
        for (Device d : devices.findByOwnerUsernameIgnoreCase(username)) {
            d.ownerUsername = null;
            devices.save(d);
            hub.deviceChanged(d);
        }
    }

    private Map<String, Object> userView(UserAccount u, List<Device> all) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("id", u.id);
        m.put("username", u.username);
        m.put("role", u.role);
        m.put("createdAt", u.createdAt);
        m.put("deviceIds", all.stream().filter(d -> u.username.equalsIgnoreCase(d.ownerUsername)).map(d -> d.id).toList());
        return m;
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

    @GetMapping("/analytics")
    public Map<String, Object> analytics(@RequestParam(defaultValue = "7") int days) { return analytics.report(days); }

    @GetMapping("/ice")
    public Map<String, Object> ice() { return Map.of("iceServers", hub.iceServers()); }

    private static boolean contains(String s, String q) { return s != null && s.toLowerCase(Locale.ROOT).contains(q); }
}
