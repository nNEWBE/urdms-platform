package com.urdms.server.service;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.domain.*;
import com.urdms.server.security.UserPrincipal;
import com.urdms.server.ws.Hub;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.HttpStatus;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;

import java.time.Instant;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Supervised exams: pushes the lock to the chosen PCs, keeps pushing it to PCs that were off or unreachable,
 * ends exams on time, records every violation and raises it live on the consoles.
 */
@Service
public class ExamService {
    private static final Logger log = LoggerFactory.getLogger(ExamService.class);

    /** AI assistants blocked when "block AI" is on (domains; subdomains are blocked too). */
    public static final List<String> AI_SITES = List.of("chatgpt.com", "chat.openai.com", "openai.com", "gemini.google.com", "bard.google.com",
            "aistudio.google.com", "notebooklm.google.com", "claude.ai", "anthropic.com", "copilot.microsoft.com", "perplexity.ai", "deepseek.com",
            "chat.deepseek.com", "poe.com", "character.ai", "grok.com", "x.ai", "meta.ai", "mistral.ai", "chat.mistral.ai", "you.com", "phind.com",
            "blackbox.ai", "kimi.com", "moonshot.cn", "qwen.ai", "chat.qwen.ai", "tongyi.aliyun.com", "yiyan.baidu.com", "doubao.com", "huggingface.co",
            "cohere.com", "pi.ai", "jasper.ai", "writesonic.com", "quillbot.com", "chatpdf.com", "monica.im", "merlin.ai", "gamma.app", "cursor.com",
            "codeium.com", "tabnine.com", "replit.com", "lmarena.ai", "together.ai", "groq.com", "duck.ai", "askjeeves.ai", "coze.com", "genspark.ai");
    public static final List<String> AI_APPS = List.of("ChatGPT.exe", "Claude.exe", "Copilot.exe", "Perplexity.exe", "Cursor.exe", "Windsurf.exe",
            "Ollama.exe", "ollama app.exe", "LM Studio.exe");

    private final ExamSessionRepository sessions;
    private final ExamViolationRepository violations;
    private final DeviceRepository devices;
    private final CommandService commands;
    private final Hub hub;
    private final AuditService audit;
    private final ObjectMapper json;

    private final Set<String> confirmed = ConcurrentHashMap.newKeySet();      // examId:deviceId
    private final Map<String, Long> lastAttempt = new ConcurrentHashMap<>();
    private final Set<String> offlineReported = ConcurrentHashMap.newKeySet();
    private final Set<String> pendingEnd = ConcurrentHashMap.newKeySet();      // examId:deviceId

    public ExamService(ExamSessionRepository sessions, ExamViolationRepository violations, DeviceRepository devices, CommandService commands,
                       Hub hub, AuditService audit, ObjectMapper json) {
        this.sessions = sessions; this.violations = violations; this.devices = devices; this.commands = commands;
        this.hub = hub; this.audit = audit; this.json = json;
    }

    public record StartReq(String title, List<Long> deviceIds, Integer durationMinutes, List<String> allowedApps, List<String> launch,
                           List<String> blockedSites, Boolean blockAi, Integer maxTabs, String notice, List<String> allowedUrls, Boolean firewallIps) {}

    public ExamSession start(StartReq r, UserPrincipal by) {
        if (r.deviceIds() == null || r.deviceIds().isEmpty()) throw bad("Choose at least one PC");
        if (r.deviceIds().size() > 500) throw bad("Too many PCs");
        List<Long> ids = r.deviceIds().stream().filter(i -> devices.existsById(i)).distinct().toList();
        if (ids.isEmpty()) throw bad("None of those PCs exist");
        for (ExamSession a : sessions.findByStatus("ACTIVE")) {
            for (String x : a.deviceIds.split(",")) if (ids.contains(Long.parseLong(x))) throw new ResponseStatusException(HttpStatus.CONFLICT,
                    "A PC you chose is already in the running exam \"" + a.title + "\". End it first.");
        }
        int dur = r.durationMinutes() == null ? 0 : r.durationMinutes();
        if (dur < 0 || dur > 24 * 60) throw bad("Duration must be 0 (no timer) to 1440 minutes");
        int tabs = r.maxTabs() == null ? 0 : r.maxTabs();
        if (tabs < 0 || tabs > 50) throw bad("Tab limit must be 0 (no limit) to 50");

        ExamSession s = new ExamSession();
        s.id = UUID.randomUUID().toString();
        s.title = r.title() == null || r.title().isBlank() ? "Exam" : r.title().trim();
        s.deviceIds = String.join(",", ids.stream().map(String::valueOf).toList());
        s.startedBy = by.username();
        s.endsAt = dur > 0 ? Instant.now().plusSeconds(dur * 60L) : null;
        Map<String, Object> cfg = new LinkedHashMap<>();
        List<String> sites = new ArrayList<>(clean(r.blockedSites()));
        boolean ai = r.blockAi() == null || r.blockAi();
        if (ai) for (String x : AI_SITES) if (!sites.contains(x)) sites.add(x);
        List<String> blockedApps = new ArrayList<>();
        if (ai) blockedApps.addAll(AI_APPS);
        cfg.put("examId", s.id);
        cfg.put("title", s.title);
        cfg.put("endsAtMs", s.endsAt == null ? 0 : s.endsAt.toEpochMilli());
        cfg.put("allowedApps", clean(r.allowedApps()));
        cfg.put("launch", clean(r.launch()));
        cfg.put("blockedApps", blockedApps);
        cfg.put("blockedSites", sites);
        cfg.put("allowedUrls", clean(r.allowedUrls()));
        cfg.put("maxTabs", tabs);
        cfg.put("notice", r.notice() == null ? "" : r.notice().trim());
        cfg.put("firewallIps", Boolean.TRUE.equals(r.firewallIps()));
        try { s.configJson = json.writeValueAsString(cfg); } catch (Exception e) { throw bad("Bad configuration"); }
        sessions.save(s);
        audit.log(by.username(), "EXAM_STARTED", s.title, ids.size() + " PC(s), " + (dur > 0 ? dur + " min" : "no timer") + ", maxTabs=" + tabs + ", ai=" + ai);
        for (long id : ids) push(s, id, by);
        broadcast(s, "exam_changed");
        return s;
    }

    private void push(ExamSession s, long deviceId, UserPrincipal by) {
        lastAttempt.put(s.id + ":" + deviceId, System.currentTimeMillis());
        try {
            Map<String, Object> cfg = config(s);
            Map<String, Object> sys = new LinkedHashMap<>(cfg);
            commands.dispatch(deviceId, "exam_system_apply", sys, by);
            commands.dispatch(deviceId, "exam_start", new LinkedHashMap<>(cfg), by);
        } catch (Exception e) {
            log.warn("exam push to {} failed: {}", deviceId, e.getMessage());
        }
    }

    @SuppressWarnings("unchecked")
    private Map<String, Object> config(ExamSession s) {
        try { return json.readValue(s.configJson, Map.class); } catch (Exception e) { return new LinkedHashMap<>(); }
    }

    public ExamSession end(String examId, UserPrincipal by, boolean timer) {
        ExamSession s = sessions.findById(examId).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "No such exam"));
        if (!"ACTIVE".equals(s.status)) return s;
        s.status = "ENDED";
        s.endedAt = Instant.now();
        s.endedBy = by.username();
        sessions.save(s);
        audit.log(by.username(), "EXAM_ENDED", s.title, timer ? "timer expired" : "ended by administrator");
        for (String x : s.deviceIds.split(",")) pull(s, Long.parseLong(x), by);
        broadcast(s, "exam_changed");
        return s;
    }

    private void pull(ExamSession s, long deviceId, UserPrincipal by) {
        String k = s.id + ":" + deviceId;
        try {
            CommandRecord a = commands.dispatch(deviceId, "exam_stop", new LinkedHashMap<>(), by);
            CommandRecord b = commands.dispatch(deviceId, "exam_system_restore", new LinkedHashMap<>(), by);
            if ("OFFLINE".equals(a.status) || "OFFLINE".equals(b.status)) pendingEnd.add(k); else pendingEnd.remove(k);
        } catch (Exception e) { pendingEnd.add(k); }
    }

    /** Ends the exam on one PC only (e.g. a student finished early, or a PC had a fault). */
    public void releaseDevice(String examId, long deviceId, UserPrincipal by) {
        ExamSession s = sessions.findById(examId).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        List<String> ids = new ArrayList<>(Arrays.asList(s.deviceIds.split(",")));
        if (!ids.remove(String.valueOf(deviceId))) throw bad("That PC is not in this exam");
        s.deviceIds = String.join(",", ids);
        pull(s, deviceId, by);
        audit.log(by.username(), "EXAM_PC_RELEASED", Hub.deviceLabel(devices.findById(deviceId).orElseThrow()), s.title);
        if (ids.isEmpty()) { s.status = "ENDED"; s.endedAt = Instant.now(); s.endedBy = by.username(); }
        sessions.save(s);
        broadcast(s, "exam_changed");
    }

    // ------------------------------------------------------------------ events from the PCs

    public void record(Device d, JsonNode ev) {
        String examId = ev.path("examId").asText("");
        String type = ev.path("type").asText("EVENT");
        if (examId.isEmpty()) examId = sessions.findByStatus("ACTIVE").stream().filter(x -> Arrays.asList(x.deviceIds.split(",")).contains(String.valueOf(d.id)))
                .map(x -> x.id).findFirst().orElse("");
        if (type.equals("EXAM_STARTED")) { confirmed.add(examId + ":" + d.id); }
        if (type.equals("EXAM_ENDED")) { pendingEnd.remove(examId + ":" + d.id); confirmed.remove(examId + ":" + d.id); }
        addViolation(examId, d, type, ev.path("severity").asText("low"), ev.path("detail").asText(""));
    }

    private void addViolation(String examId, Device d, String type, String severity, String detail) {
        ExamViolation v = new ExamViolation();
        v.examId = examId;
        v.deviceId = d.id;
        v.deviceName = Hub.deviceLabel(d);
        v.type = type;
        v.severity = severity;
        v.detail = detail.length() > 990 ? detail.substring(0, 990) : detail;
        violations.save(v);
        if (!"info".equals(severity)) audit.log("device:" + d.id, "EXAM_" + type, v.deviceName, v.detail);
        Map<String, Object> m = new LinkedHashMap<>(view(v));
        m.put("type", "exam_violation");
        m.put("kind", type);
        hub.broadcastStaff(m);
    }

    public Map<String, Object> view(ExamViolation v) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("id", v.id);
        m.put("examId", v.examId);
        m.put("deviceId", v.deviceId);
        m.put("deviceName", v.deviceName);
        m.put("kind", v.type);
        m.put("severity", v.severity);
        m.put("detail", v.detail);
        m.put("at", v.at);
        return m;
    }

    public List<Map<String, Object>> violations(String examId) {
        List<ExamViolation> l = examId == null || examId.isBlank() ? violations.findTop300ByOrderByIdDesc() : violations.findTop300ByExamIdOrderByIdDesc(examId);
        return l.stream().map(this::view).toList();
    }

    // ------------------------------------------------------------------ status

    public List<Map<String, Object>> active() {
        List<Map<String, Object>> out = new ArrayList<>();
        List<ExamSession> list = new ArrayList<>(sessions.findByStatus("ACTIVE"));
        list.addAll(sessions.findTop20ByOrderByStartedAtDesc().stream().filter(x -> !"ACTIVE".equals(x.status)).limit(5).toList());
        for (ExamSession s : list) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("id", s.id);
            m.put("title", s.title);
            m.put("status", s.status);
            m.put("startedAt", s.startedAt);
            m.put("endsAt", s.endsAt);
            m.put("endedAt", s.endedAt);
            m.put("startedBy", s.startedBy);
            m.put("config", config(s));
            List<Map<String, Object>> devs = new ArrayList<>();
            for (String x : s.deviceIds.isEmpty() ? new String[0] : s.deviceIds.split(",")) {
                long id = Long.parseLong(x);
                Map<String, Object> dm = new LinkedHashMap<>();
                dm.put("id", id);
                devices.findById(id).ifPresent(d -> { dm.put("name", Hub.deviceLabel(d)); dm.put("lab", d.lab); });
                dm.put("online", hub.isOnline(id));
                dm.put("locked", confirmed.contains(s.id + ":" + id));
                devs.add(dm);
            }
            m.put("devices", devs);
            out.add(m);
        }
        return out;
    }

    public Map<String, Object> defaults() {
        return Map.of("aiSites", AI_SITES, "aiApps", AI_APPS);
    }

    // ------------------------------------------------------------------ background work

    @Scheduled(fixedDelay = 5_000, initialDelay = 10_000)
    public void tick() {
        try {
            long now = System.currentTimeMillis();
            UserPrincipal sys = new UserPrincipal("system", Role.ADMIN);
            for (ExamSession s : sessions.findByStatus("ACTIVE")) {
                if (s.endsAt != null && now > s.endsAt.toEpochMilli()) { end(s.id, sys, true); continue; }
                for (String x : s.deviceIds.split(",")) {
                    long id = Long.parseLong(x);
                    String k = s.id + ":" + id;
                    boolean online = hub.isOnline(id);
                    Device d = devices.findById(id).orElse(null);
                    if (d == null) continue;
                    if (!online && confirmed.contains(k) && offlineReported.add(k)) {
                        addViolation(s.id, d, "DEVICE_OFFLINE", "high", "This PC dropped off the network or its agent stopped during the exam.");
                    } else if (online && offlineReported.remove(k)) {
                        addViolation(s.id, d, "DEVICE_ONLINE", "info", "This PC is back online.");
                    }
                    // A PC that was off, or never confirmed the lock, gets it as soon as it is reachable.
                    if (online && !confirmed.contains(k) && now - lastAttempt.getOrDefault(k, 0L) > 25_000) push(s, id, sys);
                }
            }
            for (String k : new ArrayList<>(pendingEnd)) {
                String[] p = k.split(":");
                long id = Long.parseLong(p[1]);
                if (hub.isOnline(id) && now - lastAttempt.getOrDefault("end" + k, 0L) > 20_000) {
                    lastAttempt.put("end" + k, now);
                    sessions.findById(p[0]).ifPresent(s -> pull(s, id, sys));
                }
            }
        } catch (Exception e) {
            log.warn("exam tick failed", e);
        }
    }

    private void broadcast(ExamSession s, String type) { hub.broadcastStaff(Map.of("type", type, "examId", s.id)); }

    private static List<String> clean(List<String> in) {
        List<String> out = new ArrayList<>();
        if (in != null) for (String x : in) {
            String t = x == null ? "" : x.trim();
            if (!t.isEmpty() && t.length() <= 300 && !t.matches(".*[\\r\\n\"].*") && !out.contains(t)) out.add(t);
        }
        return out.size() > 300 ? out.subList(0, 300) : out;
    }

    private static ResponseStatusException bad(String m) { return new ResponseStatusException(HttpStatus.BAD_REQUEST, m); }
}
