package com.urdms.server.web;

import com.fasterxml.jackson.databind.node.ObjectNode;
import com.urdms.server.domain.*;
import com.urdms.server.security.Current;
import com.urdms.server.service.AuditService;
import com.urdms.server.service.CommandService;
import com.urdms.server.service.Tokens;
import com.urdms.server.ws.Hub;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

@RestController
@RequestMapping("/api")
public class DeviceController {
    record PairingReq(String lab, Integer seatRow, Integer seatCol) {}
    record PairReq(String code, String hostname, String platform) {}
    record CommandReq(String action, Map<String, Object> args) {}
    record TamperReq(String password) {}
    record VerifyUninstallReq(String token, String password) {}
    record ProtectedApp(String key, String name) {}
    record ProtectedAppsReq(List<ProtectedApp> apps, Boolean wholeLab, String password) {}

    private final DeviceRepository devices;
    private final PairingCodeRepository codes;
    private final CommandRecordRepository commandRepo;
    private final CommandService commands;
    private final Hub hub;
    private final AuditService audit;
    private final LabRepository labs;
    private final UserAccountRepository users;
    private final Map<String, long[]> pairFailures = new ConcurrentHashMap<>();
    private final Map<String, long[]> uninstallVerifyFailures = new ConcurrentHashMap<>();

    public DeviceController(DeviceRepository devices, PairingCodeRepository codes, CommandRecordRepository commandRepo,
                            CommandService commands, Hub hub, AuditService audit, LabRepository labs, UserAccountRepository users) {
        this.labs = labs; this.users = users;
        this.devices = devices; this.codes = codes; this.commandRepo = commandRepo;
        this.commands = commands; this.hub = hub; this.audit = audit;
    }

    // ---------------------------------------------------------------- devices

    @GetMapping("/devices")
    public List<ObjectNode> list() {
        var me = Current.user();
        return devices.findAll().stream().filter(d -> me.canSee(d.ownerUsername)).map(hub::view).toList();
    }

    @GetMapping("/devices/{id}")
    public ObjectNode get(@PathVariable long id) {
        return hub.view(findVisible(id));
    }

    /** Latest thumbnail as base64 JPEG (or 404). */
    @GetMapping("/devices/{id}/thumbnail")
    public Map<String, Object> thumbnail(@PathVariable long id) {
        findVisible(id);
        var l = hub.live(id);
        if (l.thumbnail == null) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "No thumbnail yet");
        return Map.of("jpeg", l.thumbnail, "at", String.valueOf(l.thumbnailAt));
    }

    @PutMapping("/devices/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    public ObjectNode update(@PathVariable long id, @RequestBody com.fasterxml.jackson.databind.JsonNode body) {
        Device d = find(id);
        String oldOwner = d.ownerUsername;
        if (body.hasNonNull("name") && !body.get("name").asText().isBlank()) d.name = trim(body.get("name").asText(), 100);
        if (body.has("lab")) {
            String lab = body.get("lab").isNull() ? "" : body.get("lab").asText().trim();
            d.lab = lab.isEmpty() ? null : trim(lab, 100);
            if (d.lab != null) LabController.ensure(labs, d.lab);
            if (d.lab == null) { d.seatRow = null; d.seatCol = null; }
        }
        if (body.has("seatRow")) { int v = body.get("seatRow").asInt(0); d.seatRow = v <= 0 ? null : v; }
        if (body.has("seatCol")) { int v = body.get("seatCol").asInt(0); d.seatCol = v <= 0 ? null : v; }
        if ((d.seatRow == null) != (d.seatCol == null)) { d.seatRow = null; d.seatCol = null; }
        if (d.seatRow != null && d.lab != null) {
            Device clash = devices.findByLab(d.lab).stream()
                    .filter(x -> !x.id.equals(d.id) && Objects.equals(x.seatRow, d.seatRow) && Objects.equals(x.seatCol, d.seatCol))
                    .findFirst().orElse(null);
            if (clash != null) throw new ResponseStatusException(HttpStatus.CONFLICT,
                    "Seat R" + d.seatRow + "-S" + d.seatCol + " in " + d.lab + " is already taken by " + Hub.deviceLabel(clash));
        }
        if (body.has("owner")) {
            String o = body.get("owner").isNull() ? "" : body.get("owner").asText().trim();
            if (o.isEmpty()) d.ownerUsername = null;
            else {
                UserAccount u = users.findByUsername(o).orElseThrow(() -> new ResponseStatusException(HttpStatus.BAD_REQUEST, "No such user: " + o));
                if (u.role != Role.USER) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "PCs can only be assigned to client (user) accounts");
                d.ownerUsername = u.username;
            }
        }
        devices.save(d);
        audit.log(Current.name(), "DEVICE_UPDATED", Hub.deviceLabel(d), d.ownerUsername == null ? null : "owner " + d.ownerUsername);
        if (!Objects.equals(oldOwner, d.ownerUsername)) hub.deviceHiddenFrom(oldOwner, d.id);
        hub.deviceChanged(d);
        return hub.view(d);
    }

    @DeleteMapping("/devices/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, String> revoke(@PathVariable long id) {
        Device d = find(id);
        devices.delete(d);
        hub.deviceRemoved(id);
        audit.log(Current.name(), "DEVICE_REVOKED", Hub.deviceLabel(d), null);
        return Map.of("status", "revoked");
    }

    /**
     * Sets, changes, or clears the per-PC admin uninstall password. Only while the PC is connected, so the new
     * hash reaches the agent at once (an offline PC would keep enforcing the old password, or none).
     */
    @PutMapping("/devices/{id}/tamper-protection")
    @PreAuthorize("hasRole('ADMIN')")
    public ObjectNode setTamperProtection(@PathVariable long id, @RequestBody(required = false) TamperReq req) {
        Device d = find(id);
        if (!hub.isOnline(d.id)) {
            throw new ResponseStatusException(HttpStatus.CONFLICT,
                    "This PC is offline. The uninstall password can only be set or changed while the PC is connected, so it reaches the PC immediately.");
        }
        String pwd = req == null || req.password() == null ? "" : req.password();
        if (pwd.isEmpty()) {
            d.uninstallPasswordHash = null;
            devices.save(d);
            audit.log(Current.name(), "UNINSTALL_PASSWORD_CLEARED", Hub.deviceLabel(d), null);
        } else {
            if (pwd.length() < 4 || pwd.length() > 128) {
                throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Uninstall password must be 4-128 characters");
            }
            d.uninstallPasswordHash = Tokens.hashUninstallPassword(pwd);
            devices.save(d);
            audit.log(Current.name(), "UNINSTALL_PASSWORD_SET", Hub.deviceLabel(d), null);
        }
        hub.deviceChanged(d);
        hub.pushTamperConfig(d);
        return hub.view(d);
    }

    /**
     * Chooses the installed apps that nobody may uninstall on this PC without the uninstall password. The agent
     * stops any uninstaller of a listed app and asks for the password (see ProtectedApps in the agent).
     * With {@code wholeLab} the same names are applied to every PC of the lab.
     */
    @PutMapping("/devices/{id}/protected-apps")
    @PreAuthorize("hasRole('ADMIN')")
    public ObjectNode setProtectedApps(@PathVariable long id, @RequestBody ProtectedAppsReq req) {
        Device d = find(id);
        List<ProtectedApp> apps = req == null || req.apps() == null ? List.of() : req.apps().stream()
                .filter(a -> a != null && a.name() != null && !a.name().isBlank())
                .map(a -> new ProtectedApp(a.key() == null ? "" : a.key().trim(), a.name().trim()))
                .limit(200).toList();
        if (d.isTamperProtected() && unlocksProtectedApp(d, apps)) {
            String pwd = req == null ? null : req.password();
            if (pwd == null || !Tokens.verifyUninstallPassword(pwd, d.uninstallPasswordHash)) {
                audit.log(Current.name(), "PROTECTED_APPS_UNLOCK_DENIED", Hub.deviceLabel(d), null);
                throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Incorrect uninstall password");
            }
        }
        String json;
        try {
            json = apps.isEmpty() ? null : new com.fasterxml.jackson.databind.ObjectMapper().writeValueAsString(apps);
        } catch (Exception e) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Could not read the app list");
        }
        List<Device> targets = new ArrayList<>(List.of(d));
        if (req != null && Boolean.TRUE.equals(req.wholeLab()) && d.lab != null && !d.lab.isBlank()) {
            devices.findByLab(d.lab).stream().filter(o -> !o.id.equals(d.id)).forEach(targets::add);
        }
        for (Device t : targets) {
            if (!t.id.equals(d.id) && t.isTamperProtected() && unlocksProtectedApp(t, apps)) {
                // Keep existing locked apps on peer lab PCs protected when copying another PC's lock list.
                t.protectedAppsJson = mergeProtectedAppsJson(t.protectedAppsJson, apps);
            } else {
                t.protectedAppsJson = json;
            }
            devices.save(t);
            hub.deviceChanged(t);
            hub.pushTamperConfig(t);
        }
        audit.log(Current.name(), "PROTECTED_APPS_SET", Hub.deviceLabel(d),
                apps.size() + " app(s)" + (targets.size() > 1 ? " on " + targets.size() + " PCs" : ""));
        return hub.view(d);
    }

    private boolean unlocksProtectedApp(Device d, List<ProtectedApp> next) {
        for (com.fasterxml.jackson.databind.JsonNode cur : hub.protectedApps(d)) {
            String ck = cur.path("key").asText("").trim();
            String cn = cur.path("name").asText("").trim();
            boolean kept = next.stream().anyMatch(n ->
                    (!ck.isEmpty() && ck.equalsIgnoreCase(n.key()))
                    || (!cn.isEmpty() && cn.equalsIgnoreCase(n.name())));
            if (!kept) return true;
        }
        return false;
    }

    private String mergeProtectedAppsJson(String existingJson, List<ProtectedApp> additions) {
        List<ProtectedApp> merged = new ArrayList<>();
        try {
            if (existingJson != null && !existingJson.isBlank()) {
                for (var n : new com.fasterxml.jackson.databind.ObjectMapper().readTree(existingJson)) {
                    String k = n.path("key").asText("").trim(), name = n.path("name").asText("").trim();
                    if (!name.isEmpty()) merged.add(new ProtectedApp(k, name));
                }
            }
        } catch (Exception ignored) { }
        for (ProtectedApp a : additions) {
            boolean exists = merged.stream().anyMatch(m ->
                    (!a.key().isEmpty() && a.key().equalsIgnoreCase(m.key())) || a.name().equalsIgnoreCase(m.name()));
            if (!exists && merged.size() < 200) merged.add(a);
        }
        try {
            return merged.isEmpty() ? null : new com.fasterxml.jackson.databind.ObjectMapper().writeValueAsString(merged);
        } catch (Exception e) {
            return existingJson;
        }
    }

    /** Called by the PC watchdog service (SYSTEM) using device token to sync tamper hash & protected apps. */
    @GetMapping("/agents/tamper-config")
    public Map<String, Object> agentTamperConfig(
            @RequestHeader(value = "Authorization", required = false) String authHeader,
            @RequestParam(value = "token", required = false) String queryToken) {
        String token = extractAgentToken(authHeader, queryToken, null);
        if (token == null || token.isBlank()) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Missing device token");
        }
        Device d = devices.findByTokenHash(Tokens.sha256(token.trim()))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Invalid device token"));
        return Map.of(
                "tamperProtected", d.isTamperProtected(),
                "uninstallHash", d.uninstallPasswordHash == null ? "" : d.uninstallPasswordHash,
                "protectedApps", hub.protectedApps(d));
    }

    /** Called by the PC installer/agent/device-mode UI to verify a per-PC uninstall password against the server. */
    @PostMapping("/agents/verify-uninstall")
    public ResponseEntity<Map<String, Object>> verifyUninstall(
            @RequestHeader(value = "Authorization", required = false) String authHeader,
            @RequestParam(value = "token", required = false) String queryToken,
            @RequestBody(required = false) VerifyUninstallReq req,
            HttpServletRequest http) {
        String token = extractAgentToken(authHeader, queryToken, req == null ? null : req.token());
        if (token == null || token.isBlank()) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Missing device token");
        }
        Device d = devices.findByTokenHash(Tokens.sha256(token.trim()))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Invalid device token"));
        String rlKey = "dev:" + d.id + ":" + http.getRemoteAddr();
        RateLimit.check(uninstallVerifyFailures, rlKey, 10, "Too many wrong uninstall password attempts. Wait 10 minutes.");
        if (!d.isTamperProtected()) {
            return ResponseEntity.ok(Map.of("ok", true, "protected", false));
        }
        String candidate = req == null || req.password() == null ? "" : req.password();
        if (!candidate.isEmpty() && Tokens.verifyUninstallPassword(candidate, d.uninstallPasswordHash)) {
            uninstallVerifyFailures.remove(rlKey);
            audit.log("device:" + d.id, "UNINSTALL_VERIFIED", Hub.deviceLabel(d), "from " + http.getRemoteAddr());
            return ResponseEntity.ok(Map.of("ok", true, "protected", true));
        }
        RateLimit.fail(uninstallVerifyFailures, rlKey);
        audit.log("device:" + d.id, "UNINSTALL_DENIED", Hub.deviceLabel(d), "from " + http.getRemoteAddr());
        return ResponseEntity.status(HttpStatus.FORBIDDEN)
                .body(Map.of("ok", false, "protected", true, "error", "Incorrect uninstall password"));
    }

    // ---------------------------------------------------------------- pairing

    @PostMapping("/pairing-codes")
    @PreAuthorize("hasRole('ADMIN')")
    public PairingCode newCode(@RequestBody(required = false) PairingReq req) {
        codes.findAll().stream().filter(c -> c.used || c.expiresAt.isBefore(Instant.now())).forEach(codes::delete);
        PairingCode c = new PairingCode();
        do { c.code = Tokens.newPairingCode(); } while (codes.existsById(c.code));
        c.lab = req != null && req.lab() != null && !req.lab().isBlank() ? trim(req.lab(), 100) : "Lab 1";
        LabController.ensure(labs, c.lab);
        c.seatRow = req == null ? null : req.seatRow();
        c.seatCol = req == null ? null : req.seatCol();
        c.createdBy = Current.name();
        c.expiresAt = Instant.now().plus(10, ChronoUnit.MINUTES);
        codes.save(c);
        audit.log(Current.name(), "PAIRING_CODE_CREATED", c.lab, "expires " + c.expiresAt);
        return c;
    }

    /** Called by an agent (no login) with a one-time code; returns its permanent device token. */
    @PostMapping("/agents/pair")
    public Map<String, Object> pair(@RequestBody PairReq req, HttpServletRequest http) {
        String ip = http.getRemoteAddr();
        RateLimit.check(pairFailures, ip, 20, "Too many invalid pairing attempts. Wait 10 minutes.");
        if ("android".equalsIgnoreCase(Objects.requireNonNullElse(req.platform(), "windows").trim())) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Phones and tablets are not supported; only Windows PCs can be paired");
        }
        PairingCode c = req.code() == null ? null : codes.findById(req.code().trim()).orElse(null);
        if (c == null || c.used || c.expiresAt.isBefore(Instant.now())) {
            RateLimit.fail(pairFailures, ip);
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Invalid or expired pairing code");
        }
        c.used = true;
        codes.save(c);
        String token = Tokens.newDeviceToken();
        Device d = new Device();
        d.hostname = trim(Objects.requireNonNullElse(req.hostname(), "unknown"), 100);
        d.name = d.hostname;
        d.platform = trim(Objects.requireNonNullElse(req.platform(), "windows"), 20);
        d.lab = c.lab;
        boolean taken = c.seatRow != null && c.seatCol != null && devices.findByLab(c.lab).stream()
                .anyMatch(x -> Objects.equals(x.seatRow, c.seatRow) && Objects.equals(x.seatCol, c.seatCol));
        d.seatRow = taken ? null : c.seatRow;
        d.seatCol = taken ? null : c.seatCol;
        d.ip = ip;
        d.tokenHash = Tokens.sha256(token);
        devices.save(d);
        audit.log(c.createdBy, "DEVICE_PAIRED", Hub.deviceLabel(d), "from " + ip);
        hub.deviceChanged(d);
        return Map.of("deviceId", d.id, "token", token);
    }

    // ---------------------------------------------------------------- commands

    @PostMapping("/devices/{id}/commands")
    @PreAuthorize("hasRole('OPERATOR')")
    public CommandRecord command(@PathVariable long id, @RequestBody CommandReq req,
                                 @RequestParam(defaultValue = "0") int wait) {
        if (req.action() == null) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "action is required");
        CommandRecord r = commands.dispatch(id, req.action(), req.args(), Current.user());
        return "SENT".equals(r.status) && wait > 0 ? commands.await(r.id, wait) : r;
    }

    @GetMapping("/devices/{id}/commands")
    @PreAuthorize("hasRole('OPERATOR')")
    public List<CommandRecord> history(@PathVariable long id) {
        return commandRepo.findTop50ByDeviceIdOrderByCreatedAtDesc(id);
    }

    @GetMapping("/commands/{cid}")
    @PreAuthorize("hasRole('OPERATOR')")
    public CommandRecord commandStatus(@PathVariable String cid, @RequestParam(defaultValue = "0") int wait) {
        return commands.await(cid, wait);
    }

    @GetMapping("/commands/actions")
    public Map<String, Role> actions() { return CommandService.ACTIONS; }

    // ---------------------------------------------------------------- util

    private Device find(long id) {
        return devices.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "No such device"));
    }

    /** A device the caller may see; a client asking for someone else's PC gets the same 404 as for one that does not exist. */
    private Device findVisible(long id) {
        Device d = find(id);
        if (!Current.user().canSee(d.ownerUsername)) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "No such device");
        return d;
    }

    private static String extractAgentToken(String authHeader, String queryToken, String bodyToken) {
        if (queryToken != null && !queryToken.isBlank()) return queryToken.trim();
        if (authHeader != null && authHeader.regionMatches(true, 0, "Bearer ", 0, 7)) return authHeader.substring(7).trim();
        if (bodyToken != null && !bodyToken.isBlank()) return bodyToken.trim();
        return null;
    }

    private static String trim(String s, int max) {
        s = s.trim();
        return s.length() > max ? s.substring(0, max) : s;
    }
}
