package com.urdms.server.web;

import com.urdms.server.domain.Device;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.domain.LabRepository;
import com.urdms.server.security.Current;
import com.urdms.server.service.AuditService;
import com.urdms.server.service.Tokens;
import com.urdms.server.ws.Hub;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.http.HttpStatus;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.net.InetAddress;
import java.time.Instant;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * LAN enrollment: a PC that found this server on the local network asks to join, and an admin approves it
 * in the console, so nobody has to read a 6-digit code to every PC.
 *
 * The request endpoint is open (an unpaired agent has no credentials), so it is limited to private/loopback
 * addresses, rate limited, capped in number and only ever creates a pending entry. Nothing is paired until an
 * admin approves it, and the device token is handed to the agent once, to the holder of the request secret.
 */
@RestController
@RequestMapping("/api")
public class EnrollmentController {
    record EnrollReq(String hostname, String platform) {}
    record ApproveReq(String lab, Integer seatRow, Integer seatCol) {}

    private static final long TTL_MS = 30 * 60 * 1000L;
    private static final int MAX_PENDING = 60;

    private static final class Pending {
        final String id = UUID.randomUUID().toString().substring(0, 8);
        final String secret = Tokens.newDeviceToken();
        final String hostname, ip;
        final long at = System.currentTimeMillis();
        volatile long lastPoll = System.currentTimeMillis();
        volatile String status = "pending"; // pending | approved | rejected
        volatile String token;
        volatile long deviceId;

        Pending(String hostname, String ip) { this.hostname = hostname; this.ip = ip; }
    }

    private final DeviceRepository devices;
    private final LabRepository labs;
    private final Hub hub;
    private final AuditService audit;
    private final Map<String, Pending> pending = new ConcurrentHashMap<>();
    private final Map<String, long[]> requestRate = new ConcurrentHashMap<>();

    public EnrollmentController(DeviceRepository devices, LabRepository labs, Hub hub, AuditService audit) {
        this.devices = devices; this.labs = labs; this.hub = hub; this.audit = audit;
    }

    private static boolean lanAddress(String ip) {
        try {
            InetAddress a = InetAddress.getByName(ip);
            return a.isLoopbackAddress() || a.isSiteLocalAddress() || a.isLinkLocalAddress();
        } catch (Exception e) {
            return false;
        }
    }

    private void expire() {
        long now = System.currentTimeMillis();
        pending.values().removeIf(p -> now - p.at > TTL_MS || ("pending".equals(p.status) && now - p.lastPoll > 90_000));
    }

    /** Agent (no login): "I am this PC, let me in." Repeated calls from one PC reuse its entry. */
    @PostMapping("/agents/enroll-request")
    public Map<String, Object> request(@RequestBody EnrollReq req, HttpServletRequest http) {
        String ip = http.getRemoteAddr();
        if (!lanAddress(ip)) throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Enrollment is only available on the local network");
        if ("android".equalsIgnoreCase(Objects.requireNonNullElse(req.platform(), "windows").trim())) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Only Windows PCs can be enrolled");
        }
        RateLimit.check(requestRate, ip, 30, "Too many enrollment requests. Wait 10 minutes.");
        RateLimit.fail(requestRate, ip);
        expire();
        String host = Objects.requireNonNullElse(req.hostname(), "unknown").trim();
        if (host.length() > 100) host = host.substring(0, 100);
        final String h = host;
        Pending p = pending.values().stream()
                .filter(x -> "pending".equals(x.status) && x.ip.equals(ip) && x.hostname.equalsIgnoreCase(h)).findFirst().orElse(null);
        if (p == null) {
            if (pending.size() >= MAX_PENDING) throw new ResponseStatusException(HttpStatus.TOO_MANY_REQUESTS, "Too many PCs waiting; ask an admin to clear the list");
            p = new Pending(h, ip);
            pending.put(p.id, p);
            audit.log("device@" + ip, "ENROLL_REQUESTED", h, "from " + ip);
            hub.enrollmentsChanged();
        }
        return Map.of("requestId", p.id, "secret", p.secret);
    }

    record CheckReq(String token) {}

    /**
     * Agent (no login): "do you know my token?". Used when the LAN server moved to another address: the agent
     * only switches to a server that answers yes, so it never sends its token to a server that would reject it
     * (a rejection unpairs the PC).
     */
    @PostMapping("/agents/check")
    public Map<String, Object> check(@RequestBody CheckReq req) {
        boolean known = req != null && req.token() != null && !req.token().isBlank()
                && devices.findByTokenHash(Tokens.sha256(req.token())).isPresent();
        return Map.of("known", known);
    }

    /** Agent polls this until an admin decides. The token is returned once and then forgotten. */
    @GetMapping("/agents/enroll-status")
    public Map<String, Object> status(@RequestParam String id, @RequestParam String secret) {
        Pending p = pending.get(id);
        if (p == null || !Tokens.constantEquals(p.secret, secret)) {
            return Map.of("status", "expired");
        }
        p.lastPoll = System.currentTimeMillis();
        if ("approved".equals(p.status) && p.token != null) {
            Map<String, Object> out = Map.of("status", "approved", "deviceId", p.deviceId, "token", p.token);
            pending.remove(id);
            return out;
        }
        if ("rejected".equals(p.status)) {
            pending.remove(id);
            return Map.of("status", "rejected");
        }
        return Map.of("status", "pending");
    }

    @GetMapping("/enrollments")
    @PreAuthorize("hasRole('ADMIN')")
    public List<Map<String, Object>> list() {
        expire();
        return pending.values().stream().filter(p -> "pending".equals(p.status))
                .sorted(Comparator.comparingLong(p -> p.at))
                .map(p -> Map.<String, Object>of("id", p.id, "hostname", p.hostname, "ip", p.ip, "requestedAt", Instant.ofEpochMilli(p.at).toString()))
                .toList();
    }

    @PostMapping("/enrollments/{id}/approve")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> approve(@PathVariable String id, @RequestBody(required = false) ApproveReq req) {
        Pending p = pending.get(id);
        if (p == null || !"pending".equals(p.status)) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "That request is gone; the PC will ask again");
        String lab = req != null && req.lab() != null && !req.lab().isBlank() ? req.lab().trim() : "Lab 1";
        if (lab.length() > 100) lab = lab.substring(0, 100);
        LabController.ensure(labs, lab);
        String token = Tokens.newDeviceToken();
        Device d = new Device();
        d.hostname = p.hostname;
        d.name = p.hostname;
        d.platform = "windows";
        d.lab = lab;
        d.ip = p.ip;
        Integer row = req == null ? null : req.seatRow(), col = req == null ? null : req.seatCol();
        final String labName = lab;
        boolean taken = row != null && col != null && devices.findByLab(labName).stream()
                .anyMatch(x -> Objects.equals(x.seatRow, row) && Objects.equals(x.seatCol, col));
        d.seatRow = taken ? null : row;
        d.seatCol = taken ? null : col;
        d.tokenHash = Tokens.sha256(token);
        devices.save(d);
        p.deviceId = d.id;
        p.token = token;
        p.status = "approved";
        audit.log(Current.name(), "DEVICE_ENROLLED", Hub.deviceLabel(d), "from " + p.ip);
        hub.deviceChanged(d);
        hub.enrollmentsChanged();
        return Map.of("deviceId", d.id);
    }

    @PostMapping("/enrollments/{id}/reject")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> reject(@PathVariable String id) {
        Pending p = pending.get(id);
        if (p != null) {
            p.status = "rejected";
            audit.log(Current.name(), "ENROLL_REJECTED", p.hostname, "from " + p.ip);
            hub.enrollmentsChanged();
        }
        return Map.of("ok", true);
    }

    /** Number of PCs waiting, for the console's badge. */
    public int pendingCount() {
        expire();
        return (int) pending.values().stream().filter(p -> "pending".equals(p.status)).count();
    }
}
