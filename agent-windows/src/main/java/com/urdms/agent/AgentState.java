package com.urdms.agent;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;

/**
 * Live state next to the config file, so the console app's Device mode screen can show whether this
 * PC's agent is running and connected, and can stop the process it started in an earlier run.
 */
public final class AgentState {
    private AgentState() {}

    public static Path file() { return AgentConfig.file().resolveSibling("agent.state"); }

    static void write(String state) {
        try {
            Files.createDirectories(file().getParent());
            Files.writeString(file(), "pid=" + ProcessHandle.current().pid() + "\nstate=" + state + "\n");
        } catch (IOException ignored) { }
    }

    static void clear() {
        try { Files.deleteIfExists(file()); } catch (IOException ignored) { }
    }

    /** Keeps the file in step with the server link until the JVM exits. */
    private static volatile ServerConnection current;

    /** The live server connection (for exam mode's network check), or null before start-up. */
    public static ServerConnection connection() { return current; }

    static void publish(ServerConnection conn) {
        current = conn;
        write("connecting");
        Runtime.getRuntime().addShutdownHook(new Thread(AgentState::clear));
        Thread t = new Thread(() -> {
            String last = null;
            while (true) {
                String s = conn.isRevoked() ? "rejected" : conn.isConnected() ? "connected" : "disconnected";
                // Another process (an old agent exiting, a re-pair) may have deleted the file: put it back,
                // otherwise Device mode shows this running agent as stopped/offline.
                if (!s.equals(last) || !Files.exists(file())) {
                    write(s);
                    last = s;
                }
                try {
                    Thread.sleep(1000);
                } catch (InterruptedException e) {
                    return;
                }
            }
        }, "urdms-state");
        t.setDaemon(true);
        t.start();
    }
}
