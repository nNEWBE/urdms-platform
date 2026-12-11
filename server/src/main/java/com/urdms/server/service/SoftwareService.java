package com.urdms.server.service;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.urdms.server.domain.*;
import com.urdms.server.ws.Hub;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.*;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.time.Instant;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Installer packages, app icons and the hand-over of administrator jobs to a PC's SYSTEM-level runner.
 * A job is just a command the administrator already dispatched: the agent marks it "delegated" and the runner
 * claims it here, so nothing a local user does can make the runner execute anything the server did not queue.
 */
@Service
public class SoftwareService {
    public static final Set<String> ELEVATED_ACTIONS = Set.of("install_app", "install_package", "uninstall_app", "batch_uninstall",
            "exam_system_apply", "exam_system_restore");

    private final InstallerPackageRepository packages;
    private final CommandRecordRepository commands;
    private final Hub hub;
    private final AuditService audit;
    private final ObjectMapper json;
    private final Path root = Path.of(System.getProperty("urdms.data", "data"), "software");

    private static final class Job {
        final long deviceId;
        final long delegatedAt = System.currentTimeMillis();
        volatile boolean claimed;
        Job(long d) { deviceId = d; }
    }
    private final Map<String, Job> jobs = new ConcurrentHashMap<>();

    public SoftwareService(InstallerPackageRepository packages, CommandRecordRepository commands, Hub hub, AuditService audit, ObjectMapper json) {
        this.packages = packages; this.commands = commands; this.hub = hub; this.audit = audit; this.json = json;
    }

    // ------------------------------------------------------------------ packages

    public InstallerPackage savePackage(String name, String filename, String kind, String silentArgs, InputStream in, String by) throws IOException {
        Files.createDirectories(root.resolve("packages"));
        InstallerPackage p = new InstallerPackage();
        p.id = UUID.randomUUID().toString();
        p.name = name; p.filename = filename; p.kind = kind; p.silentArgs = silentArgs; p.uploadedBy = by;
        Path f = packageFile(p.id);
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            try (DigestInputStream din = new DigestInputStream(in, md)) { Files.copy(din, f, StandardCopyOption.REPLACE_EXISTING); }
            p.sha256 = HexFormat.of().formatHex(md.digest());
            p.size = Files.size(f);
        } catch (java.security.NoSuchAlgorithmException e) { throw new IOException(e); }
        packages.save(p);
        audit.log(by, "PACKAGE_UPLOADED", p.name, p.filename + " sha256=" + p.sha256 + " args=" + (silentArgs == null ? "" : silentArgs));
        return p;
    }

    public Path packageFile(String id) { return root.resolve("packages").resolve(id.replaceAll("[^A-Za-z0-9-]", "") + ".bin"); }

    public void deletePackage(InstallerPackage p, String by) {
        try { Files.deleteIfExists(packageFile(p.id)); } catch (IOException ignored) { }
        packages.delete(p);
        audit.log(by, "PACKAGE_DELETED", p.name, p.filename);
    }

    // ------------------------------------------------------------------ icons

    public Path iconFile(String key) { return root.resolve("icons").resolve(key.replaceAll("[^a-f0-9]", "") + ".png"); }

    public List<String> missingIcons(Collection<String> keys) {
        List<String> out = new ArrayList<>();
        for (String k : keys) if (k != null && k.matches("[a-f0-9]{20}") && !Files.exists(iconFile(k))) out.add(k);
        return out;
    }

    public void saveIcon(String key, byte[] png) throws IOException {
        if (key == null || !key.matches("[a-f0-9]{20}") || png.length < 60 || png.length > 64 * 1024) return;
        if (!(png[0] == (byte) 0x89 && png[1] == 'P' && png[2] == 'N' && png[3] == 'G')) return; // only real PNGs
        Files.createDirectories(root.resolve("icons"));
        Files.write(iconFile(key), png);
    }

    // ------------------------------------------------------------------ elevated jobs

    public void delegate(String jobId, long deviceId) {
        CommandRecord r = commands.findById(jobId).orElse(null);
        if (r == null || r.deviceId != deviceId || !ELEVATED_ACTIONS.contains(r.action) || r.finishedAt != null) return;
        jobs.putIfAbsent(jobId, new Job(deviceId));
    }

    /** The oldest delegated job of this device that no runner has claimed yet, or null. */
    public synchronized Map<String, Object> claimNext(long deviceId) {
        Optional<Map.Entry<String, Job>> next = jobs.entrySet().stream()
                .filter(e -> e.getValue().deviceId == deviceId && !e.getValue().claimed)
                .min(Comparator.comparingLong(e -> e.getValue().delegatedAt));
        if (next.isEmpty()) return null;
        CommandRecord r = commands.findById(next.get().getKey()).orElse(null);
        if (r == null) { jobs.remove(next.get().getKey()); return null; }
        next.get().getValue().claimed = true;
        r.status = "RUNNING";
        commands.save(r);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("jobId", r.id);
        out.put("action", r.action);
        try { out.put("args", json.readTree(r.argsJson)); } catch (Exception e) { out.put("args", Map.of()); }
        audit.log("device:" + deviceId, "ELEVATED_JOB_STARTED", r.action, r.id);
        return out;
    }

    /** The runner reports a finished job: finish the command exactly as if the agent had replied. */
    public void complete(String jobId, long deviceId, boolean ok, JsonNode output) {
        Job j = jobs.get(jobId);
        if (j == null || j.deviceId != deviceId) return;
        jobs.remove(jobId);
        CommandRecord r = commands.findById(jobId).orElse(null);
        if (r == null) return;
        ObjectNode m = json.createObjectNode();
        m.put("type", "command_result");
        m.put("commandId", jobId);
        m.put("action", r.action);
        m.put("ok", ok);
        if (output != null) m.set("output", output);
        hub.agentMessage(deviceId, m);
        audit.log("device:" + deviceId, ok ? "ELEVATED_JOB_OK" : "ELEVATED_JOB_FAILED", r.action, r.id);
    }

    /** A delegated job nobody claimed means the SYSTEM task is missing or broken: say so instead of hanging. */
    @Scheduled(fixedDelay = 15_000, initialDelay = 30_000)
    public void sweep() {
        long now = System.currentTimeMillis();
        for (Map.Entry<String, Job> e : new ArrayList<>(jobs.entrySet())) {
            Job j = e.getValue();
            boolean stuck = (!j.claimed && now - j.delegatedAt > 120_000) || (j.claimed && now - j.delegatedAt > 3 * 3600_000L);
            if (!stuck) continue;
            ObjectNode out = json.createObjectNode();
            out.put("error", j.claimed ? "The elevated runner stopped responding." : "The elevated runner on this PC did not pick the job up within 2 minutes. "
                    + "Run the one-time admin setup on the PC (install-autostart.cmd as Administrator) and try again.");
            complete(e.getKey(), j.deviceId, false, json.getNodeFactory().textNode(out.get("error").asText()));
        }
        // Never keep records of finished jobs
        jobs.entrySet().removeIf(en -> commands.findById(en.getKey()).map(r -> r.finishedAt != null).orElse(true));
    }
}
