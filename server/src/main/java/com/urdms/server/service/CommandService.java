package com.urdms.server.service;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.domain.*;
import com.urdms.server.security.UserPrincipal;
import com.urdms.server.ws.Hub;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;

import java.time.Instant;
import java.util.*;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

/**
 * Validates and dispatches remote commands. Only allow-listed actions are accepted;
 * there is deliberately no "run arbitrary shell" action.
 */
@Service
public class CommandService {
    /** Minimum role per action. */
    public static final Map<String, Role> ACTIONS = Map.ofEntries(
            Map.entry("lock", Role.OPERATOR),
            Map.entry("message", Role.OPERATOR),
            Map.entry("list_apps", Role.OPERATOR),
            Map.entry("list_processes", Role.OPERATOR),
            Map.entry("kill_process", Role.OPERATOR),
            Map.entry("cancel_shutdown", Role.OPERATOR),
            Map.entry("sync_telemetry", Role.OPERATOR),
            Map.entry("restart", Role.ADMIN),
            Map.entry("shutdown", Role.ADMIN),
            Map.entry("logoff", Role.ADMIN),
            Map.entry("install_app", Role.ADMIN),
            Map.entry("uninstall_app", Role.ADMIN),
            Map.entry("launch_app", Role.ADMIN),
            Map.entry("update_agent", Role.ADMIN));

    private static final Pattern WINGET_ID = Pattern.compile("[A-Za-z0-9][A-Za-z0-9._+-]{1,127}");

    private final CommandRecordRepository repo;
    private final DeviceRepository devices;
    private final CatalogItemRepository catalog;
    private final Hub hub;
    private final AuditService audit;
    private final ObjectMapper json;
    private final AgentReleaseService releases;
    private final Map<String, CompletableFuture<CommandRecord>> waiting = new ConcurrentHashMap<>();

    public CommandService(CommandRecordRepository repo, DeviceRepository devices, CatalogItemRepository catalog,
                          Hub hub, AuditService audit, ObjectMapper json, AgentReleaseService releases) {
        this.repo = repo; this.devices = devices; this.catalog = catalog;
        this.hub = hub; this.audit = audit; this.json = json; this.releases = releases;
        hub.onCommandResult(this::complete);
    }

    public CommandRecord dispatch(long deviceId, String action, Map<String, Object> args, UserPrincipal user) {
        Role need = ACTIONS.get(action);
        if (need == null) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Unknown action: " + action);
        if (!user.atLeast(need)) throw new ResponseStatusException(HttpStatus.FORBIDDEN, action + " requires role " + need);
        Device d = devices.findById(deviceId).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "No such device"));
        Map<String, Object> a = new LinkedHashMap<>(args == null ? Map.of() : args);
        validate(action, a);

        CommandRecord r = new CommandRecord();
        r.id = UUID.randomUUID().toString();
        r.deviceId = deviceId;
        r.action = action;
        r.requestedBy = user.username();
        try { r.argsJson = json.writeValueAsString(a); } catch (Exception e) { r.argsJson = "{}"; }

        boolean sent = hub.sendToAgent(deviceId, Map.of("type", "command", "commandId", r.id, "action", action, "args", a));
        r.status = sent ? "SENT" : "OFFLINE";
        if (!sent) { r.output = "Device is offline"; r.finishedAt = Instant.now(); }
        repo.save(r);
        if (sent) waiting.put(r.id, new CompletableFuture<>());
        audit.log(user.username(), "COMMAND_" + action.toUpperCase(Locale.ROOT), Hub.deviceLabel(d), r.argsJson + " -> " + r.status);
        return r;
    }

    private void validate(String action, Map<String, Object> a) {
        switch (action) {
            case "message" -> {
                String t = String.valueOf(a.getOrDefault("text", "")).trim();
                if (t.isEmpty() || t.length() > 500) throw bad("message.text must be 1-500 chars");
                a.put("text", t);
            }
            case "install_app" -> {
                Object cid = a.get("catalogId");
                CatalogItem item = cid == null ? null : catalog.findById(Long.valueOf(String.valueOf(cid))).orElse(null);
                if (item == null) throw bad("install_app needs a catalogId from the approved catalog");
                if (!WINGET_ID.matcher(item.wingetId).matches()) throw bad("Catalog item has an invalid winget id");
                a.put("wingetId", item.wingetId);
                a.put("name", item.name);
            }
            case "uninstall_app" -> {
                // The agent only accepts keys it reported itself via list_apps, so this cannot inject a command.
                String key = String.valueOf(a.getOrDefault("appKey", ""));
                if (key.isBlank() || key.length() > 512) throw bad("uninstall_app needs appKey from list_apps");
            }
            case "kill_process" -> {
                Object pid = a.get("pid");
                Object name = a.get("name");
                if (pid == null && (name == null || String.valueOf(name).isBlank())) throw bad("kill_process needs pid or name");
                if (name != null && !String.valueOf(name).matches("[A-Za-z0-9 ._-]{1,128}")) throw bad("invalid process name");
            }
            case "launch_app" -> {
                String p = String.valueOf(a.getOrDefault("path", ""));
                if (p.isBlank() || p.length() > 400 || !p.toLowerCase(Locale.ROOT).matches(".*\\.(exe|lnk)$"))
                    throw bad("launch_app.path must be an .exe or .lnk path");
            }
            case "update_agent" -> {
                // The checksum the agent verifies against comes from the published release, never from
                // the caller, so nobody can talk a PC into accepting a different build.
                if (!releases.exists()) throw bad("Publish an agent build before pushing an update");
                a.clear();
                a.put("sha256", releases.sha256());
                a.put("version", releases.info().get("version"));
            }
            case "restart", "shutdown" -> {
                int delay = Integer.parseInt(String.valueOf(a.getOrDefault("delaySeconds", 30)));
                if (delay < 0 || delay > 3600) throw bad("delaySeconds must be 0-3600");
                a.put("delaySeconds", delay);
            }
            default -> { }
        }
    }

    private static ResponseStatusException bad(String m) { return new ResponseStatusException(HttpStatus.BAD_REQUEST, m); }

    private void complete(JsonNode m) {
        String id = m.path("commandId").asText();
        repo.findById(id).ifPresent(r -> {
            r.status = m.path("ok").asBoolean() ? "OK" : "FAILED";
            JsonNode out = m.get("output");
            r.output = out == null ? null : (out.isTextual() ? out.asText() : out.toString());
            r.finishedAt = Instant.now();
            repo.save(r);
            CompletableFuture<CommandRecord> f = waiting.remove(id);
            if (f != null) f.complete(r);
        });
    }

    /** Waits up to {@code seconds} for the agent's result; returns the latest record either way. */
    public CommandRecord await(String id, int seconds) {
        CompletableFuture<CommandRecord> f = waiting.get(id);
        if (f != null && seconds > 0) {
            try { return f.get(Math.min(seconds, 120), TimeUnit.SECONDS); } catch (Exception ignored) { }
        }
        return repo.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
    }
}
