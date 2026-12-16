package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import javax.jmdns.JmDNS;
import javax.jmdns.ServiceInfo;
import javax.swing.*;
import java.awt.*;
import java.net.InetAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.Map;

/** One-time pairing: server URL + 6-digit code (from the admin console) -> permanent device token. */
public final class Pairing {
    private static final ObjectMapper JSON = new ObjectMapper();

    private Pairing() {}

    /** Looks for "_urdms._tcp" on the LAN for up to {@code ms} milliseconds. */
    public static String discover(int ms) {
        try (JmDNS jmdns = JmDNS.create(InetAddress.getLocalHost())) {
            ServiceInfo[] found = jmdns.list("_urdms._tcp.local.", ms);
            for (ServiceInfo s : found) {
                for (InetAddress a : s.getInet4Addresses()) {
                    return "http://" + a.getHostAddress() + ":" + s.getPort();
                }
            }
        } catch (Exception e) {
            Log.warn("mDNS discovery failed: " + e.getMessage());
        }
        return null;
    }

    public static AgentConfig pair(String serverUrl, String code) throws Exception {
        String url = serverUrl.trim().replaceAll("/+$", "");
        if (!url.startsWith("http://") && !url.startsWith("https://")) url = "http://" + url;
        String body = JSON.writeValueAsString(Map.of(
                "code", code.trim(),
                "hostname", SystemInfo.hostname(),
                "platform", "windows"));
        HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(8)).build();
        HttpResponse<String> res = http.send(HttpRequest.newBuilder(URI.create(url + "/api/agents/pair"))
                .timeout(Duration.ofSeconds(15))
                .header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(body)).build(), HttpResponse.BodyHandlers.ofString());
        JsonNode j = JSON.readTree(res.body());
        if (res.statusCode() != 200) throw new IllegalStateException(j.path("message").asText("Pairing failed (HTTP " + res.statusCode() + ")"));
        AgentConfig c = AgentConfig.load();
        c.serverUrl = url;
        c.token = j.get("token").asText();
        c.deviceId = j.get("deviceId").asLong();
        c.save();
        return c;
    }

    /** Interactive pairing dialog. Returns null if the user cancels. */
    public static AgentConfig dialog() {
        String guess = LanEnroll.findServer(3000);
        JTextField server = new JTextField(guess != null ? guess : "http://", 28);
        JTextField code = new JTextField(8);
        JPanel p = new JPanel(new GridLayout(0, 1, 4, 4));
        p.add(new JLabel("This PC is not yet registered with the lab server."));
        p.add(new JLabel("Server address" + (guess != null ? " (found on the LAN):" : ":")));
        p.add(server);
        p.add(new JLabel("Pairing code from the admin console (6 digits), or leave it empty and ask to join:"));
        p.add(code);
        Object[] options = {"Pair with code", "Ask to join", "Cancel"};
        while (true) {
            int r = JOptionPane.showOptionDialog(null, p, "URDMS Agent - Pair this PC",
                    JOptionPane.DEFAULT_OPTION, JOptionPane.PLAIN_MESSAGE, null, options, options[guess != null ? 1 : 0]);
            if (r != 0 && r != 1) return null;
            if (r == 1) {
                try {
                    JOptionPane pane = new JOptionPane("Waiting for an admin to approve this PC in the console...\nKeep this window open.",
                            JOptionPane.INFORMATION_MESSAGE, JOptionPane.DEFAULT_OPTION, null, new Object[]{"Cancel"});
                    JDialog wait = pane.createDialog("URDMS Agent - Waiting for approval");
                    wait.setModal(false);
                    wait.setVisible(true);
                    try {
                        AgentConfig c = LanEnroll.enroll(server.getText(), 15 * 60_000L, () -> !wait.isVisible());
                        wait.dispose();
                        JOptionPane.showMessageDialog(null, "Approved. Device ID: " + c.deviceId);
                        return c;
                    } finally {
                        wait.dispose();
                    }
                } catch (Exception e) {
                    JOptionPane.showMessageDialog(null, "Could not join: " + e.getMessage(), "URDMS", JOptionPane.ERROR_MESSAGE);
                    continue;
                }
            }
            if (!code.getText().trim().matches("\\d{6}")) {
                JOptionPane.showMessageDialog(null, "The pairing code must be 6 digits.");
                continue;
            }
            try {
                AgentConfig c = pair(server.getText(), code.getText());
                JOptionPane.showMessageDialog(null, "Paired successfully. Device ID: " + c.deviceId);
                return c;
            } catch (Exception e) {
                JOptionPane.showMessageDialog(null, "Pairing failed: " + e.getMessage(), "URDMS", JOptionPane.ERROR_MESSAGE);
            }
        }
    }
}
