package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.sun.jna.platform.win32.User32;

import javax.swing.*;
import java.awt.*;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.charset.Charset;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.function.BiConsumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Executes allow-listed commands from the server. Every action is explicit — there is no
 * "run any shell command" path. Long-running actions run on a worker thread.
 */
public final class CommandExecutor {
    private static final Set<String> PROTECTED = Set.of("system", "smss.exe", "csrss.exe", "wininit.exe", "winlogon.exe",
            "lsass.exe", "services.exe", "svchost.exe", "dwm.exe", "explorer.exe", "java.exe", "javaw.exe");
    private static final Pattern WINGET_ID = Pattern.compile("[A-Za-z0-9][A-Za-z0-9._+-]{1,127}");

    private final AgentConfig cfg;

    public CommandExecutor(AgentConfig cfg) { this.cfg = cfg; }

    private final ExecutorService worker = Executors.newFixedThreadPool(2, r -> {
        Thread t = new Thread(r, "command-worker");
        t.setDaemon(true);
        return t;
    });

    /** Result callback: (ok, output). Output may be a String or a JSON-serializable object. */
    public void execute(String action, JsonNode args, BiConsumer<Boolean, Object> done) {
        worker.submit(() -> {
            try {
                Object out = run(action, args);
                done.accept(true, out);
            } catch (Exception e) {
                Log.error("Command " + action + " failed", e);
                done.accept(false, e.getMessage() == null ? e.toString() : e.getMessage());
            }
        });
    }

    private Object run(String action, JsonNode a) throws Exception {
        return switch (action) {
            case "lock" -> {
                if (!User32.INSTANCE.LockWorkStation().booleanValue()) throw new IllegalStateException("LockWorkStation failed");
                yield "Workstation locked";
            }
            case "message" -> {
                String text = a.path("text").asText();
                String from = a.path("from").asText("Lab administrator");
                SwingUtilities.invokeLater(() -> showMessage(from, text));
                yield "Message shown";
            }
            case "restart" -> exec(30, "shutdown", "/r", "/t", String.valueOf(a.path("delaySeconds").asInt(30)),
                    "/c", "Restart requested by the lab administrator.");
            case "shutdown" -> exec(30, "shutdown", "/s", "/t", String.valueOf(a.path("delaySeconds").asInt(30)),
                    "/c", "Shutdown requested by the lab administrator.");
            case "logoff" -> exec(30, "shutdown", "/l");
            case "cancel_shutdown" -> exec(30, "shutdown", "/a");
            case "list_apps" -> InstalledApps.summary();
            case "list_processes" -> SystemInfo.processes(a.path("limit").asInt(80));
            case "kill_process" -> kill(a);
            case "install_app" -> install(a.path("wingetId").asText(), a.path("name").asText());
            case "uninstall_app" -> uninstall(a.path("appKey").asText());
            case "batch_uninstall" -> batchUninstall(a.path("appKeys"));
            case "launch_app" -> launch(a.path("path").asText());
            case "list_files" -> FileManager.listFiles(a.path("path").asText(""));
            case "mkdir" -> FileManager.mkdir(a.path("path").asText());
            case "delete_file" -> FileManager.delete(a.path("path").asText());
            case "pull_file" -> FileManager.pullFile(cfg, a.path("transferId").asText(), a.path("path").asText());
            case "upload_file" -> FileManager.uploadFile(cfg, a.path("transferId").asText(), a.path("targetDir").asText(),
                    a.path("filename").asText(), a.path("sha256").asText(""));
            // The download address is built from this agent's own server, never taken from the
            // command, so a tampered command cannot point the updater at another host.
            case "update_agent" -> AgentUpdater.update(
                    cfg.serverUrl.replaceAll("/+$", "") + "/api/agents/release/jar?token=" + cfg.token,
                    a.path("sha256").asText());
            default -> throw new IllegalArgumentException("Unsupported action: " + action);
        };
    }

    private static void showMessage(String from, String text) {
        JOptionPane pane = new JOptionPane(text, JOptionPane.INFORMATION_MESSAGE);
        JDialog d = pane.createDialog("Message from " + from);
        d.setAlwaysOnTop(true);
        d.setModal(false);
        d.setVisible(true);
        d.toFront();
    }

    private static Object kill(JsonNode a) throws Exception {
        List<ProcessHandle> targets = new ArrayList<>();
        if (a.hasNonNull("pid")) {
            ProcessHandle.of(a.get("pid").asLong()).ifPresent(targets::add);
        } else {
            String want = a.path("name").asText().toLowerCase(Locale.ROOT);
            String wantExe = want.endsWith(".exe") ? want : want + ".exe";
            ProcessHandle.allProcesses().forEach(p -> p.info().command().ifPresent(c -> {
                String n = Path.of(c).getFileName().toString().toLowerCase(Locale.ROOT);
                if (n.equals(wantExe)) targets.add(p);
            }));
        }
        if (targets.isEmpty()) throw new IllegalStateException("No matching process (it may be running as another user)");
        long self = ProcessHandle.current().pid();
        int killed = 0;
        for (ProcessHandle p : targets) {
            String n = SystemInfo.processName((int) p.pid()).toLowerCase(Locale.ROOT);
            if (p.pid() == self || p.pid() <= 4 || PROTECTED.contains(n)) throw new SecurityException("Refusing to kill protected process " + n);
            if (p.destroyForcibly()) killed++;
        }
        return "Terminated " + killed + " process(es)";
    }

    private static String install(String wingetId, String name) throws Exception {
        if (!WINGET_ID.matcher(wingetId).matches()) throw new IllegalArgumentException("Invalid winget id");
        String out = exec(1800, "winget", "install", "--id", wingetId, "--exact", "--silent",
                "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity");
        return "Installed " + name + " (" + wingetId + ")\n" + tail(out);
    }

    private static String uninstall(String appKey) throws Exception {
        InstalledApps.App app = InstalledApps.byKey(appKey)
                .orElseThrow(() -> new IllegalArgumentException("App not found on this PC (refresh the app list)"));
        String cmd;
        if (app.quietUninstallString() != null) {
            cmd = app.quietUninstallString();
        } else if (InstalledApps.isMsi(app.uninstallString())) {
            Matcher m = Pattern.compile("\\{[0-9A-Fa-f-]{36}\\}").matcher(app.uninstallString());
            if (!m.find()) throw new IllegalStateException("Cannot find MSI product code");
            cmd = "msiexec.exe /x " + m.group() + " /qn /norestart";
        } else {
            // No silent option registered; the vendor's uninstaller may show a window on the PC.
            cmd = app.uninstallString();
        }
        // The command line comes from this PC's own registry (written by the installer), never from the network.
        String out = exec(1800, "cmd.exe", "/c", cmd);
        return "Uninstall finished for " + app.name() + "\n" + tail(out);
    }

    private static Map<String, Object> batchUninstall(JsonNode keys) {
        if (keys == null || !keys.isArray() || keys.isEmpty()) {
            throw new IllegalArgumentException("appKeys list is required");
        }
        List<Map<String, Object>> results = new ArrayList<>();
        int okCount = 0;
        int failCount = 0;
        for (JsonNode k : keys) {
            String appKey = k.asText("").trim();
            if (appKey.isEmpty()) continue;
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("appKey", appKey);
            try {
                item.put("output", uninstall(appKey));
                item.put("ok", true);
                okCount++;
            } catch (Exception e) {
                item.put("ok", false);
                item.put("output", e.getMessage() == null ? e.toString() : e.getMessage());
                failCount++;
            }
            results.add(item);
        }
        Map<String, Object> summary = new LinkedHashMap<>();
        summary.put("total", results.size());
        summary.put("succeeded", okCount);
        summary.put("failed", failCount);
        summary.put("results", results);
        return summary;
    }

    private static String launch(String path) throws Exception {
        Path p = Path.of(path);
        if (!Files.isRegularFile(p)) throw new IllegalArgumentException("File not found: " + path);
        String lower = path.toLowerCase(Locale.ROOT);
        if (!lower.endsWith(".exe") && !lower.endsWith(".lnk")) throw new IllegalArgumentException("Only .exe or .lnk allowed");
        new ProcessBuilder("cmd.exe", "/c", "start", "", path).start();
        return "Launched " + p.getFileName();
    }

    /** Runs a process with a timeout; throws if the exit code is non-zero. */
    static String exec(int timeoutSec, String... cmd) throws Exception {
        Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
        ByteArrayOutputStream buf = new ByteArrayOutputStream();
        Thread reader = new Thread(() -> {
            try (InputStream in = p.getInputStream()) { in.transferTo(buf); } catch (Exception ignored) { }
        });
        reader.start();
        if (!p.waitFor(timeoutSec, TimeUnit.SECONDS)) {
            p.destroyForcibly();
            throw new IllegalStateException("Timed out after " + timeoutSec + "s");
        }
        reader.join(2000);
        String out = buf.toString(Charset.defaultCharset()).replaceAll("[\\r\\x08]", "").replaceAll("[-\\\\|/] ?\\n", "");
        if (p.exitValue() != 0) throw new IllegalStateException("Exit code " + p.exitValue() + ": " + tail(out));
        return out.isBlank() ? "OK" : out.trim();
    }

    private static String tail(String s) {
        if (s == null) return "";
        s = s.trim();
        return s.length() > 3000 ? "..." + s.substring(s.length() - 3000) : s;
    }
}
