package com.urdms.agent;

import javax.swing.*;

/**
 * URDMS Windows agent entry point.
 *
 * Usage:
 *   java -jar urdms-agent.jar                       (pairs interactively on first run, then connects)
 *   java -jar urdms-agent.jar --pair URL CODE       (non-interactive pairing for scripted lab deployment)
 *   java -jar urdms-agent.jar --unpair              (forget server and token)
 */
public final class AgentMain {
    private AgentMain() {}

    public static void main(String[] args) throws Exception {
        try { UIManager.setLookAndFeel(UIManager.getSystemLookAndFeelClassName()); } catch (Exception ignored) { }

        if (args.length >= 3 && args[0].equals("--pair")) {
            AgentConfig c;
            try {
                c = Pairing.pair(args[1], args[2]);
            } catch (Exception e) {
                // Device mode in the console app shows this line to the user, so keep it readable.
                String why = e.getMessage() == null || e.getMessage().isBlank()
                        ? "cannot reach " + args[1]
                        : e.getMessage();
                System.err.println("Pairing failed: " + why);
                System.exit(1);
                return;
            }
            System.out.println("Paired as device " + c.deviceId + ". Config: " + AgentConfig.file());
            if (args.length < 4 || !args[3].equals("--run")) return;
        }
        if (args.length >= 1 && args[0].equals("--unpair")) {
            java.nio.file.Files.deleteIfExists(AgentConfig.file());
            AgentState.clear();
            System.out.println("Removed " + AgentConfig.file());
            return;
        }

        AgentConfig cfg = AgentConfig.load();
        if (!cfg.isPaired()) {
            cfg = Pairing.dialog();
            if (cfg == null) {
                System.out.println("Not paired - exiting.");
                System.exit(1);
            }
        }

        Log.info("URDMS agent " + ServerConnection.VERSION + " on " + SystemInfo.hostname() + " -> " + cfg.serverUrl);
        ServerConnection conn = new ServerConnection(cfg);
        AgentConfig finalCfg = cfg;
        SwingUtilities.invokeAndWait(() -> new TrayUi(conn, finalCfg).install());
        AgentState.publish(conn);
        conn.start();
        Thread.currentThread().join();
    }
}
