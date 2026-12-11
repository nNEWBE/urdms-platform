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
            Map.entry("restart", Role.ADMIN),
            Map.entry("shutdown", Role.ADMIN),
            Map.entry("logoff", Role.ADMIN),
            Map.entry("install_app", Role.ADMIN),
            Map.entry("uninstall_app", Role.ADMIN),
            Map.entry("batch_uninstall", Role.ADMIN),
            Map.entry("launch_app", Role.ADMIN),
            Map.entry("open_path", Role.ADMIN),
            Map.entry("install_package", Role.ADMIN),
            Map.entry("winget_search", Role.ADMIN),
            Map.entry("exam_start", Role.ADMIN),
            Map.entry("exam_stop", Role.ADMIN),
            Map.entry("exam_status", Role.OPERATOR),
            Map.entry("exam_notice", Role.OPERATOR),
            Map.entry("exam_system_apply", Role.ADMIN),
            Map.entry("exam_system_restore", Role.ADMIN),
            Map.entry("update_agent", Role.ADMIN),
            Map.entry("update_app", Role.ADMIN),
            Map.entry("list_files", Role.OPERATOR),
            Map.entry("mkdir", Role.OPERATOR),
            Map.entry("delete_file", Role.OPERATOR),
            Map.entry("pull_file", Role.OPERATOR),
            Map.entry("upload_file", Role.OPERATOR));

    private static final Pattern WINGET_ID = Pattern.compile("[A-Za-z0-9][A-Za-z0-9._+-]{1,127}");

    private final CommandRecordRepository repo;
    private final DeviceRepository devices;
    private final CatalogItemRepository catalog;
    private final InstallerPackageRepository packageRepo;
    private final Hub hub;
    private final AuditService audit;
    private final ObjectMapper json;
    private final AgentReleaseService releases;
    private final Map<String, CompletableFuture<CommandRecord>> waiting = new ConcurrentHashMap<>();

    public CommandService(CommandRecordRepository repo, DeviceRepository devices, CatalogItemRepository catalog,
                          InstallerPackageRepository packageRepo, Hub hub, AuditService audit, ObjectMapper json, AgentReleaseService releases) {
        this.packageRepo = packageRepo;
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
        validate(action, a, d);

        CommandRecord r = new CommandRecord();
        r.id = UUID.randomUUID().toString();
        r.deviceId = deviceId;
        r.action = action;
        r.requestedBy = user.username();
        // Administrator actions are run by the PC's SYSTEM-level runner; it finds the job by this id.
        if (SoftwareService.ELEVATED_ACTIONS.contains(action)) a.put("jobId", r.id);
        try { r.argsJson = json.writeValueAsString(a); } catch (Exception e) { r.argsJson = "{}"; }

        boolean sent = hub.sendToAgent(deviceId, Map.of("type", "command", "commandId", r.id, "action", action, "args", a));
        r.status = sent ? "SENT" : "OFFLINE";
        if (!sent) { r.output = "Device is offline"; r.finishedAt = Instant.now(); }
        repo.save(r);
        if (sent) waiting.put(r.id, new CompletableFuture<>());
        audit.log(user.username(), "COMMAND_" + action.toUpperCase(Locale.ROOT), Hub.deviceLabel(d), r.argsJson + " -> " + r.status);
        return r;
    }

    private void validate(String action, Map<String, Object> a, Device d) {
        switch (action) {
            case "message" -> {
                String t = String.valueOf(a.getOrDefault("text", "")).trim();
                if (t.isEmpty() || t.length() > 500) throw bad("message.text must be 1-500 chars");
                a.put("text", t);
            }
            case "install_app" -> {
                Object cid = a.get("catalogId");
                String wid;
                String name;
                if (cid != null) {
                    CatalogItem item = catalog.findById(Long.valueOf(String.valueOf(cid))).orElse(null);
                    if (item == null) throw bad("Unknown catalog item");
                    wid = item.wingetId;
                    name = item.name;
                } else { // any winget package ID (admin-only action)
                    wid = String.valueOf(a.getOrDefault("wingetId", "")).trim();
                    name = String.valueOf(a.getOrDefault("name", wid)).trim();
                }
                if (wid == null || !WINGET_ID.matcher(wid).matches()) throw bad("Invalid winget package ID");
                if (name.isBlank() || name.length() > 120) name = wid;
                String scope = String.valueOf(a.getOrDefault("scope", "machine"));
                if (!scope.equals("machine") && !scope.equals("user")) throw bad("scope must be machine or user");
                a.clear();
                a.put("platform", "windows");
                a.put("name", name);
                a.put("wingetId", wid);
                a.put("scope", scope);
            }
            case "install_package" -> {
                InstallerPackage p = packageRepo.findById(String.valueOf(a.getOrDefault("packageId", ""))).orElse(null);
                if (p == null) throw bad("Unknown installer package (upload it first)");
                String args = a.get("silentArgs") == null ? p.silentArgs : String.valueOf(a.get("silentArgs"));
                if (args != null && (args.length() > 400 || args.matches(".*[&|<>^%\\r\\n].*"))) throw bad("Invalid silent arguments");
                a.clear();
                a.put("packageId", p.id);
                a.put("name", p.name);
                a.put("filename", p.filename);
                a.put("sha256", p.sha256);
                a.put("kind", p.kind);
                a.put("silentArgs", args == null ? "" : args);
            }
            case "winget_search" -> {
                String q = String.valueOf(a.getOrDefault("query", "")).trim();
                if (q.isEmpty() || q.length() > 100 || !q.matches("[\\p{L}\\p{N} ._+\\-]+")) throw bad("Enter a search term");
                a.clear();
                a.put("query", q);
            }
            case "uninstall_app" -> {
                // The agent only accepts keys it reported itself via list_apps, so this cannot inject a command.
                String key = String.valueOf(a.getOrDefault("appKey", ""));
                if (key.isBlank() || key.length() > 512) throw bad("uninstall_app needs appKey from list_apps");
                String appName = a.get("appName") == null ? "" : String.valueOf(a.remove("appName")).trim();
                authorizeProtectedUninstall(d, a, List.of(key), appName.isEmpty() ? List.of() : List.of(appName));
            }
            case "batch_uninstall" -> {
                Object raw = a.get("appKeys");
                if (!(raw instanceof List<?> list) || list.isEmpty() || list.size() > 50) {
                    throw bad("batch_uninstall requires 1-50 appKeys");
                }
                List<String> clean = new ArrayList<>();
                for (Object o : list) {
                    String k = o == null ? "" : String.valueOf(o).trim();
                    if (k.isEmpty() || k.length() > 512) throw bad("Invalid appKey in batch_uninstall");
                    clean.add(k);
                }
                List<String> names = new ArrayList<>();
                Object rawNames = a.remove("appNames");
                if (rawNames instanceof List<?> nl) {
                    for (Object o : nl) if (o != null && !String.valueOf(o).isBlank()) names.add(String.valueOf(o).trim());
                }
                a.put("appKeys", clean);
                authorizeProtectedUninstall(d, a, clean, names);
            }
            case "kill_process" -> {
                Object pid = a.get("pid");
                Object name = a.get("name");
                if (pid == null && (name == null || String.valueOf(name).isBlank())) throw bad("kill_process needs pid or name");
                if (name != null && !String.valueOf(name).matches("[A-Za-z0-9 ._-]{1,128}")) throw bad("invalid process name");
            }
            case "launch_app" -> {
                String p = String.valueOf(a.getOrDefault("path", ""));
                String key = String.valueOf(a.getOrDefault("appKey", ""));
                if (key.isBlank() && (p.isBlank() || p.length() > 400 || !p.toLowerCase(Locale.ROOT).matches(".*\\.(exe|lnk)$")))
                    throw bad("launch_app needs an appKey from list_apps or an .exe/.lnk path");
                if (key.length() > 512) throw bad("appKey too long");
            }
            case "open_path" -> {
                String p = String.valueOf(a.getOrDefault("path", ""));
                if (p.isBlank() || p.length() > 500 || p.matches("(?s).*[\\p{Cntrl}\"<>|].*")) throw bad("open_path needs a valid folder or file path");
                a.keySet().retainAll(java.util.Set.of("path"));
            }
            case "update_app" -> a.clear();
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
            case "list_files" -> {
                String p = String.valueOf(a.getOrDefault("path", "")).trim();
                if (p.length() > 1024) throw bad("list_files.path too long");
                a.put("path", p);
                String sort = String.valueOf(a.getOrDefault("sort", "name"));
                if (!Set.of("name", "size", "date", "type").contains(sort)) throw bad("sort must be name, size, date or type");
                a.put("sort", sort);
                a.put("desc", Boolean.parseBoolean(String.valueOf(a.getOrDefault("desc", false))));
                a.put("offset", Math.max(0, Integer.parseInt(String.valueOf(a.getOrDefault("offset", 0)))));
                a.put("limit", Math.max(1, Math.min(5000, Integer.parseInt(String.valueOf(a.getOrDefault("limit", 2000))))));
                a.put("showHidden", Boolean.parseBoolean(String.valueOf(a.getOrDefault("showHidden", true))));
            }
            case "mkdir", "delete_file" -> {
                String p = String.valueOf(a.getOrDefault("path", "")).trim();
                if (p.isEmpty() || p.length() > 1024) throw bad(action + ".path must be 1-1024 chars");
                a.put("path", p);
            }
            case "pull_file" -> {
                String p = String.valueOf(a.getOrDefault("path", "")).trim();
                String tid = String.valueOf(a.getOrDefault("transferId", "")).trim();
                if (p.isEmpty() || p.length() > 1024 || tid.isEmpty()) throw bad("pull_file needs path and transferId");
                a.put("path", p);
                a.put("transferId", tid);
            }
            case "upload_file" -> {
                String tid = String.valueOf(a.getOrDefault("transferId", "")).trim();
                String dir = String.valueOf(a.getOrDefault("targetDir", "")).trim();
                String name = String.valueOf(a.getOrDefault("filename", "")).trim();
                if (tid.isEmpty() || dir.isEmpty() || name.isEmpty() || dir.length() > 1024 || name.length() > 255) {
                    throw bad("upload_file needs transferId, targetDir, and filename");
                }
                a.put("transferId", tid);
                a.put("targetDir", dir);
                a.put("filename", name);
            }
            default -> { }
        }
    }

    private void authorizeProtectedUninstall(Device d, Map<String, Object> a, List<String> keys, List<String> names) {
        Object rawPwd = a.remove("uninstallPassword");
        String pwd = rawPwd == null ? null : String.valueOf(rawPwd);
        boolean lockedMatch = false;
        if (d.protectedAppsJson != null && !d.protectedAppsJson.isBlank()) {
            try {
                JsonNode arr = json.readTree(d.protectedAppsJson);
                for (JsonNode n : arr) {
                    String pk = n.path("key").asText("").trim();
                    String pn = n.path("name").asText("").trim();
                    boolean hitKey = !pk.isEmpty() && keys.stream().anyMatch(k -> k.equalsIgnoreCase(pk));
                    boolean hitName = !pn.isEmpty() && names.stream().anyMatch(nm -> nm.equalsIgnoreCase(pn));
                    if (hitKey || hitName) {
                        lockedMatch = true;
                        break;
                    }
                }
            } catch (Exception ignored) { }
        }
        if (!lockedMatch && !d.isTamperProtected()) return;
        if (lockedMatch && d.isTamperProtected()) {
            if (pwd == null || !Tokens.verifyUninstallPassword(pwd, d.uninstallPasswordHash)) {
                audit.log("server", "PROTECTED_APP_UNINSTALL_DENIED", Hub.deviceLabel(d), String.join(",", keys));
                throw new ResponseStatusException(HttpStatus.FORBIDDEN, "This app is locked. Enter this PC's uninstall password to uninstall it.");
            }
            a.put("unlockAuthorized", true);
        } else if (pwd != null && !pwd.isEmpty() && d.isTamperProtected()) {
            if (!Tokens.verifyUninstallPassword(pwd, d.uninstallPasswordHash)) {
                throw new ResponseStatusException(HttpStatus.FORBIDDEN, "Incorrect uninstall password.");
            }
            a.put("unlockAuthorized", true);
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
