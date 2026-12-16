package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.net.DatagramPacket;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.MulticastSocket;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Map;
import java.util.function.BooleanSupplier;

/**
 * Joining a server on the local network without a pairing code.
 *
 * The server broadcasts "URDMS1|port|name" on UDP 47808 ({@code LanBeacon}). This class listens for it, asks the
 * server to enroll this PC, and waits while an admin approves it in the console. The device token is returned
 * once to this process, which holds the request secret.
 */
public final class LanEnroll {
    private static final ObjectMapper JSON = new ObjectMapper();
    public static final int BEACON_PORT = 47808;

    private LanEnroll() {}

    /** Listens for the server beacon; returns "http://ip:port" or null if none is heard within {@code ms}. */
    public static String discover(int ms) {
        long end = System.currentTimeMillis() + ms;
        try (MulticastSocket s = new MulticastSocket(null)) {
            s.setReuseAddress(true);
            s.bind(new InetSocketAddress(BEACON_PORT));
            byte[] buf = new byte[256];
            while (true) {
                long left = end - System.currentTimeMillis();
                if (left <= 0) return null;
                s.setSoTimeout((int) left);
                DatagramPacket p = new DatagramPacket(buf, buf.length);
                try {
                    s.receive(p);
                } catch (java.net.SocketTimeoutException e) {
                    return null;
                }
                String[] f = new String(p.getData(), 0, p.getLength(), StandardCharsets.UTF_8).split("\\|");
                if (f.length >= 2 && f[0].equals("URDMS1")) {
                    try {
                        int port = Integer.parseInt(f[1].trim());
                        return "http://" + p.getAddress().getHostAddress() + ":" + port;
                    } catch (NumberFormatException ignored) { }
                }
            }
        } catch (Exception e) {
            Log.warn("LAN beacon listen failed: " + e.getMessage());
            return null;
        }
    }

    /** Beacon first, then mDNS (some networks pass one and not the other). */
    public static String findServer(int ms) {
        // The server may be this very PC (the console app's built-in server): no network needed.
        if (isServer("http://127.0.0.1:8080")) return "http://127.0.0.1:8080";
        String s = discover(ms);
        return s != null ? s : Pairing.discover(Math.min(ms, 2500));
    }

    private static boolean isServer(String url) {
        try {
            HttpResponse<String> r = HttpClient.newBuilder().connectTimeout(Duration.ofMillis(600)).build()
                    .send(HttpRequest.newBuilder(URI.create(url + "/api/health")).timeout(Duration.ofSeconds(1)).GET().build(),
                            HttpResponse.BodyHandlers.ofString());
            return r.statusCode() == 200 && r.body().contains("urdms-server");
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * Asks {@code serverUrl} to enroll this PC and blocks until an admin approves, rejects, or {@code cancelled}
     * returns true / {@code timeoutMs} passes. Saves the config on approval.
     */
    public static AgentConfig enroll(String serverUrl, long timeoutMs, BooleanSupplier cancelled) throws Exception {
        String url = serverUrl.trim().replaceAll("/+$", "");
        if (!url.startsWith("http://") && !url.startsWith("https://")) url = "http://" + url;
        HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(8)).build();
        long end = System.currentTimeMillis() + timeoutMs;
        String id = null, secret = null;
        while (System.currentTimeMillis() < end && !cancelled.getAsBoolean()) {
            try {
                if (id == null) {
                    String body = JSON.writeValueAsString(Map.of("hostname", SystemInfo.hostname(), "platform", "windows"));
                    HttpResponse<String> r = http.send(HttpRequest.newBuilder(URI.create(url + "/api/agents/enroll-request"))
                            .timeout(Duration.ofSeconds(15)).header("Content-Type", "application/json")
                            .POST(HttpRequest.BodyPublishers.ofString(body)).build(), HttpResponse.BodyHandlers.ofString());
                    JsonNode j = JSON.readTree(r.body());
                    if (r.statusCode() != 200) throw new IllegalStateException(j.path("message").asText("The server refused the request (HTTP " + r.statusCode() + ")"));
                    id = j.get("requestId").asText();
                    secret = j.get("secret").asText();
                    Log.info("Asked " + url + " to join; waiting for an admin to approve this PC");
                }
                HttpResponse<String> r = http.send(HttpRequest.newBuilder(URI.create(url + "/api/agents/enroll-status?id="
                                + java.net.URLEncoder.encode(id, StandardCharsets.UTF_8) + "&secret=" + java.net.URLEncoder.encode(secret, StandardCharsets.UTF_8)))
                        .timeout(Duration.ofSeconds(15)).GET().build(), HttpResponse.BodyHandlers.ofString());
                JsonNode j = JSON.readTree(r.body());
                switch (j.path("status").asText()) {
                    case "approved" -> {
                        AgentConfig c = AgentConfig.load();
                        c.serverUrl = url;
                        c.token = j.get("token").asText();
                        c.deviceId = j.get("deviceId").asLong();
                        c.save();
                        return c;
                    }
                    case "rejected" -> throw new IllegalStateException("An admin declined this PC.");
                    case "expired" -> id = null; // the server forgot us (restart, timeout): ask again
                    default -> { }
                }
            } catch (java.io.IOException | InterruptedException e) {
                // server unreachable for a moment: keep trying until the timeout
                if (e instanceof InterruptedException) throw e;
            }
            Thread.sleep(2000);
        }
        throw new IllegalStateException(cancelled.getAsBoolean() ? "Cancelled." : "Nobody approved this PC in time.");
    }

    /** Convenience for headless callers (Device mode): find the server, then enroll. */
    public static AgentConfig discoverAndEnroll(String serverUrlOrNull, long timeoutMs) throws Exception {
        String url = serverUrlOrNull;
        if (url == null || url.isBlank()) {
            url = findServer(6000);
            if (url == null) throw new IllegalStateException("No URDMS server found on this network.");
        }
        return enroll(url, timeoutMs, () -> false);
    }
}
