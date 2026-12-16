package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.net.InetAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.Map;

/**
 * A lab with no internet often has no fixed addresses: the teacher's PC (the server) can come back with another
 * IP after a restart. When a LAN server stops answering, the agent listens for the server beacon and moves to the
 * announced address, but only if that server confirms it knows this PC's token. A server that does not know the
 * token would reject the connection, and a rejection unpairs the PC, so nothing is risked on a stranger.
 */
final class LanMove {
    private static final ObjectMapper JSON = new ObjectMapper();

    private LanMove() {}

    /** True for http(s)://private, link-local or loopback IPv4/IPv6 addresses; hosted (internet) servers never move. */
    static boolean isLanServer(String url) {
        try {
            String host = URI.create(url).getHost();
            if (host == null) return false;
            if (!host.matches("[0-9.]+") && !host.contains(":")) return false; // a name: DNS handles moves
            InetAddress a = InetAddress.getByName(host);
            return a.isSiteLocalAddress() || a.isLinkLocalAddress() || a.isLoopbackAddress();
        } catch (Exception e) {
            return false;
        }
    }

    /** The server's new address, or null when none is heard or it does not know this PC. */
    static String find(AgentConfig cfg) {
        String found = LanEnroll.discover(5000);
        if (found == null || sameServer(found, cfg.serverUrl)) return null;
        try {
            HttpResponse<String> r = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(3)).build()
                    .send(HttpRequest.newBuilder(URI.create(found + "/api/agents/check"))
                            .timeout(Duration.ofSeconds(5)).header("Content-Type", "application/json")
                            .POST(HttpRequest.BodyPublishers.ofString(JSON.writeValueAsString(Map.of("token", cfg.token))))
                            .build(), HttpResponse.BodyHandlers.ofString());
            JsonNode j = JSON.readTree(r.body());
            return r.statusCode() == 200 && j.path("known").asBoolean(false) ? found : null;
        } catch (Exception e) {
            return null;
        }
    }

    private static boolean sameServer(String a, String b) {
        return a.replaceAll("/+$", "").equalsIgnoreCase(b.replaceAll("/+$", ""));
    }
}
