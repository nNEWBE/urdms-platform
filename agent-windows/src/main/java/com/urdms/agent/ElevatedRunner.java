package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Entry point of the SYSTEM scheduled task "URDMS Elevated". Claims the jobs the administrator queued for this PC
 * from the server, runs them with full rights and no desktop (so no prompt can appear), and reports each result.
 * Stays up a little while after the last job so jobs queued meanwhile are not missed (a second start is ignored
 * by the task while this one runs).
 */
public final class ElevatedRunner {
    private ElevatedRunner() {}

    public static void main(String[] args) {
        AgentConfig cfg = AgentConfig.load();
        if (!cfg.isPaired()) { Log.warn("Runner: this PC is not paired."); return; }
        Log.info("Elevated runner started (elevated=" + Elevation.isElevated() + ")");
        ExamSystem.restoreIfExpired();
        long idleSince = System.currentTimeMillis();
        while (System.currentTimeMillis() - idleSince < 20_000) {
            JsonNode job = Elevation.get(cfg, "/api/agents/software/jobs/next");
            if (job == null || job.path("jobId").asText().isBlank()) {
                try { Thread.sleep(2500); } catch (InterruptedException e) { return; }
                continue;
            }
            runJob(cfg, job);
            idleSince = System.currentTimeMillis();
        }
        Log.info("Elevated runner finished.");
    }

    private static void runJob(AgentConfig cfg, JsonNode job) {
        String id = job.path("jobId").asText();
        String action = job.path("action").asText();
        Log.info("Job " + id + ": " + action);
        Map<String, Object> res = new LinkedHashMap<>();
        try {
            Object out = ElevatedActions.run(cfg, action, job.path("args"));
            res.put("ok", true);
            res.put("output", out);
        } catch (Throwable t) {
            Log.error("Job " + id + " failed", t);
            res.put("ok", false);
            res.put("output", t.getMessage() == null ? t.toString() : t.getMessage());
        }
        for (int i = 0; i < 5 && !Elevation.post(cfg, "/api/agents/software/jobs/" + Elevation.enc(id) + "/result", res); i++) {
            try { Thread.sleep(3000); } catch (InterruptedException e) { return; }
        }
    }
}
