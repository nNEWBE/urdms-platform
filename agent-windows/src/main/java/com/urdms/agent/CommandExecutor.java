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

    public CommandExecutor(AgentConfig cfg) {
        this.cfg = cfg;
        Thread.ofPlatform().daemon().name("exam-resume").start(() -> ExamMode.resume(cfg));
    }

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
                if (out == Elevation.DEFERRED) return; // the SYSTEM runner reports this result to the server itself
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
            case "restart" -> exec(15, "shutdown", "/r", "/f", "/t", String.valueOf(Math.max(0, a.path("delaySeconds").asInt(0))),
                    "/c", "Restart requested by the lab administrator.");
            case "shutdown" -> exec(15, "shutdown", "/s", "/f", "/t", String.valueOf(Math.max(0, a.path("delaySeconds").asInt(0))),
                    "/c", "Shutdown requested by the lab administrator.");
            case "logoff" -> exec(30, "shutdown", "/l");
            case "cancel_shutdown" -> exec(30, "shutdown", "/a");
            case "list_apps" -> {
                List<Map<String, Object>> apps = InstalledApps.summary();
                AppIcons.syncAsync(cfg);
                yield apps;
            }
            case "install_app", "install_package", "uninstall_app", "batch_uninstall", "exam_system_apply", "exam_system_restore" -> {
                // Only whitelist the uninstaller in the user-session gate when the server authorized unlocking it.
                if (action.equals("uninstall_app") && a.path("unlockAuthorized").asBoolean(false)) {
                    ProtectedApps.allowKey(a.path("appKey").asText(""));
                }
                if (action.equals("batch_uninstall") && a.path("unlockAuthorized").asBoolean(false)) {
                    a.path("appKeys").forEach(k -> ProtectedApps.allowKey(k.asText("")));
                }
                yield Elevation.runElevated(cfg, action, a);
            }
            case "update_app" -> AppSelfUpdate.check(cfg, true);
            case "winget_search" -> SoftwareOps.wingetSearch(a.path("query").asText());
            case "exam_start", "exam_stop", "exam_status", "exam_notice" -> ExamMode.command(cfg, action, a);
            case "list_processes" -> SystemInfo.processes(a.path("limit").asInt(80));
            case "kill_process" -> kill(a);
            case "open_path" -> SoftwareOps.openPath(a.path("path").asText(""));
            case "launch_app" -> SoftwareOps.launch(a.path("appKey").asText(""), a.path("path").asText(""));
            case "list_files" -> FileManager.listFiles(a);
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
