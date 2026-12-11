package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;

import java.util.*;

/** The administrator-level actions, run either by the agent (when elevated) or by {@link ElevatedRunner}. */
public final class ElevatedActions {
    private ElevatedActions() {}

    public static Object run(AgentConfig cfg, String action, JsonNode a) throws Exception {
        return switch (action) {
            case "install_app" -> {
                String id = a.path("wingetId").asText();
                String name = a.path("name").asText(id);
                yield SoftwareOps.wingetInstall(id, name, a.path("scope").asText("machine"), a.path("version").asText(""));
            }
            case "install_package" -> SoftwareOps.installPackage(cfg, a);
            case "uninstall_app" -> uninstallSingle(a.path("appKey").asText(), a.path("unlockAuthorized").asBoolean(false));
            case "batch_uninstall" -> batchUninstall(a.path("appKeys"), a.path("unlockAuthorized").asBoolean(false));
            case "exam_system_apply" -> ExamSystem.apply(a);
            case "exam_system_restore" -> ExamSystem.restore();
            default -> throw new IllegalArgumentException("Unsupported elevated action: " + action);
        };
    }

    private static Map<String, Object> uninstallSingle(String key, boolean authorized) throws Exception {
        InstalledApps.App app = InstalledApps.byKey(key).orElse(null);
        String name = app != null ? app.name() : "";
        if (AppLockGuard.isKeyOrNameProtected(key, name) && !authorized) {
            throw new SoftwareOps.OpException("Blocked: " + (name.isEmpty() ? key : name) + " is locked. Enter this PC's uninstall password to remove it.");
        }
        AppLockGuard.beforeAuthorizedUninstall(key);
        boolean removed = false;
        try {
            Map<String, Object> out = SoftwareOps.uninstall(key);
            removed = true;
            return out;
        } finally {
            AppLockGuard.afterUninstallAttempt(key, removed);
        }
    }

    private static Map<String, Object> batchUninstall(JsonNode keys, boolean authorized) {
        if (keys == null || !keys.isArray() || keys.isEmpty()) throw new IllegalArgumentException("appKeys list is required");
        List<Map<String, Object>> results = new ArrayList<>();
        int ok = 0, fail = 0;
        for (JsonNode k : keys) {
            String key = k.asText("").trim();
            if (key.isEmpty()) continue;
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("appKey", key);
            try {
                Map<String, Object> r = uninstallSingle(key, authorized);
                item.put("ok", true);
                item.put("output", r.get("summary"));
                ok++;
            } catch (Exception e) {
                item.put("ok", false);
                item.put("output", e.getMessage() == null ? e.toString() : e.getMessage());
                fail++;
            }
            results.add(item);
        }
        Map<String, Object> s = new LinkedHashMap<>();
        s.put("total", results.size());
        s.put("succeeded", ok);
        s.put("failed", fail);
        s.put("results", results);
        s.put("summary", ok + " removed, " + fail + " failed");
        return s;
    }
}
