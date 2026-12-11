package com.urdms.agent;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Properties;

/** Persistent agent settings in %ProgramData%\URDMS (shared by all users) or %APPDATA%\URDMS as fallback. */
public final class AgentConfig {
    public String serverUrl;
    public String token;
    public long deviceId;
    public boolean allowExit;
    /** Start this agent at logon after a restart (see {@link Autostart}). On unless turned off. */
    public boolean autoStart = true;

    private static Path dir() {
        String override = System.getenv("URDMS_AGENT_HOME");
        if (override != null && !override.isBlank()) return Path.of(override);
        String pd = System.getenv("ProgramData");
        Path p = pd == null ? null : Path.of(pd, "URDMS");
        if (p != null) {
            try {
                Files.createDirectories(p);
                if (Files.isWritable(p)) return p;
            } catch (IOException ignored) { }
        }
        return Path.of(System.getProperty("user.home"), "AppData", "Roaming", "URDMS");
    }

    public static Path file() { return dir().resolve("agent.properties"); }

    public static AgentConfig load() {
        AgentConfig c = new AgentConfig();
        Path f = file();
        if (Files.exists(f)) {
            Properties p = new Properties();
            try (InputStream in = Files.newInputStream(f)) {
                p.load(in);
            } catch (IOException e) {
                Log.warn("Cannot read " + f + ": " + e.getMessage());
            }
            c.serverUrl = p.getProperty("serverUrl");
            c.token = p.getProperty("token");
            c.deviceId = Long.parseLong(p.getProperty("deviceId", "0"));
            c.allowExit = Boolean.parseBoolean(p.getProperty("allowExit", "false"));
            c.autoStart = Boolean.parseBoolean(p.getProperty("autoStart", "true"));
        }
        return c;
    }

    public void save() throws IOException {
        Properties p = new Properties();
        p.setProperty("serverUrl", serverUrl);
        p.setProperty("token", token);
        p.setProperty("deviceId", String.valueOf(deviceId));
        p.setProperty("allowExit", String.valueOf(allowExit));
        p.setProperty("autoStart", String.valueOf(autoStart));
        Files.createDirectories(file().getParent());
        try (OutputStream out = Files.newOutputStream(file())) {
            p.store(out, "URDMS agent - keep this file private (contains the device token)");
        }
    }

    public boolean isPaired() { return serverUrl != null && token != null && !token.isBlank(); }

    /** http(s)://host:port  ->  ws(s)://host:port/ws/agent?token=... */
    public String wsUrl() {
        String base = serverUrl.replaceAll("/+$", "");
        String ws = base.startsWith("https://") ? "wss://" + base.substring(8)
                : base.startsWith("http://") ? "ws://" + base.substring(7) : "ws://" + base;
        return ws + "/ws/agent?token=" + token;
    }
}
