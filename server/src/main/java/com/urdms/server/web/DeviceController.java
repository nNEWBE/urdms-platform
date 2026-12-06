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
    record DeviceUpdate(String name, String lab, Integer seatRow, Integer seatCol) {}
    record CommandReq(String action, Map<String, Object> args) {}

    private final DeviceRepository devices;
    private final PairingCodeRepository codes;
    private final CommandRecordRepository commandRepo;
    private final CommandService commands;
    private final Hub hub;
    private final AuditService audit;
    private final Map<String, long[]> pairFailures = new ConcurrentHashMap<>();

    public DeviceController(DeviceRepository devices, PairingCodeRepository codes, CommandRecordRepository commandRepo,
                            CommandService commands, Hub hub, AuditService audit) {
        this.devices = devices; this.codes = codes; this.commandRepo = commandRepo;
        this.commands = commands; this.hub = hub; this.audit = audit;
    }

    // ---------------------------------------------------------------- devices

    @GetMapping("/devices")
    public List<ObjectNode> list() {
        return devices.findAll().stream().map(hub::view).toList();
    }

    @GetMapping("/devices/{id}")
    public ObjectNode get(@PathVariable long id) {
        return hub.view(find(id));
    }

    /** Latest thumbnail as base64 JPEG (or 404). */
    @GetMapping("/devices/{id}/thumbnail")
    public Map<String, Object> thumbnail(@PathVariable long id) {
        find(id);
        var l = hub.live(id);
        if (l.thumbnail == null) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "No thumbnail yet");
        return Map.of("jpeg", l.thumbnail, "at", String.valueOf(l.thumbnailAt));
    }

    @PutMapping("/devices/{id}")
    @PreAuthorize("hasRole('ADMIN')")
    public ObjectNode update(@PathVariable long id, @RequestBody DeviceUpdate u) {
        Device d = find(id);
        if (u.name() != null && !u.name().isBlank()) d.name = trim(u.name(), 100);
        if (u.lab() != null && !u.lab().isBlank()) d.lab = trim(u.lab(), 100);
        if (u.seatRow() != null) d.seatRow = u.seatRow() <= 0 ? null : u.seatRow();
        if (u.seatCol() != null) d.seatCol = u.seatCol() <= 0 ? null : u.seatCol();
        devices.save(d);
        audit.log(Current.name(), "DEVICE_UPDATED", Hub.deviceLabel(d), null);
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

    // ---------------------------------------------------------------- pairing

    @PostMapping("/pairing-codes")
    @PreAuthorize("hasRole('ADMIN')")
    public PairingCode newCode(@RequestBody(required = false) PairingReq req) {
        codes.findAll().stream().filter(c -> c.used || c.expiresAt.isBefore(Instant.now())).forEach(codes::delete);
        PairingCode c = new PairingCode();
        do { c.code = Tokens.newPairingCode(); } while (codes.existsById(c.code));
        c.lab = req != null && req.lab() != null && !req.lab().isBlank() ? trim(req.lab(), 100) : "Lab 1";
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
        d.seatRow = c.seatRow;
        d.seatCol = c.seatCol;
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

    private static String trim(String s, int max) {
        s = s.trim();
        return s.length() > max ? s.substring(0, max) : s;
    }
}
