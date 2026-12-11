package com.urdms.server.web;

import com.fasterxml.jackson.databind.JsonNode;
import com.urdms.server.domain.*;
import com.urdms.server.security.Current;
import com.urdms.server.service.ExamService;
import com.urdms.server.service.Tokens;
import org.springframework.http.HttpStatus;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.util.List;
import java.util.Map;

/** Exam mode: start/end, live status, violation feed (console), and the violation reports from the PCs (agent). */
@RestController
public class ExamController {
    private final ExamService exams;
    private final DeviceRepository devices;

    public ExamController(ExamService exams, DeviceRepository devices) { this.exams = exams; this.devices = devices; }

    @GetMapping("/api/exam/defaults")
    @PreAuthorize("hasRole('OPERATOR')")
    public Map<String, Object> defaults() { return exams.defaults(); }

    @GetMapping("/api/exam/active")
    @PreAuthorize("hasRole('OPERATOR')")
    public List<Map<String, Object>> active() { return exams.active(); }

    @GetMapping("/api/exam/violations")
    @PreAuthorize("hasRole('OPERATOR')")
    public List<Map<String, Object>> violations(@RequestParam(required = false) String examId) { return exams.violations(examId); }

    @PostMapping("/api/exam/start")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> start(@RequestBody ExamService.StartReq r) {
        ExamSession s = exams.start(r, Current.user());
        return Map.of("id", s.id, "title", s.title);
    }

    @PostMapping("/api/exam/{id}/end")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, String> end(@PathVariable String id) {
        exams.end(id, Current.user(), false);
        return Map.of("status", "ended");
    }

    @PostMapping("/api/exam/{id}/devices/{deviceId}/release")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, String> release(@PathVariable String id, @PathVariable long deviceId) {
        exams.releaseDevice(id, deviceId, Current.user());
        return Map.of("status", "released");
    }

    /** From the agent (device token): a violation or a lifecycle event of the exam lock. */
    @PostMapping("/api/agents/exam/event")
    public Map<String, String> event(@RequestParam("token") String token, @RequestBody JsonNode ev) {
        Device d = devices.findByTokenHash(Tokens.sha256(token == null ? "" : token))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Invalid device token"));
        exams.record(d, ev);
        return Map.of("status", "ok");
    }
}
