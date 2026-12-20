package com.urdms.server;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.domain.Device;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.service.Tokens;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.client.TestRestTemplate;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.*;

import java.io.ByteArrayOutputStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.WebSocket;
import java.nio.ByteBuffer;
import java.util.Map;
import java.util.concurrent.*;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT, properties = {
        "spring.datasource.url=jdbc:h2:mem:urdms-bcast;DB_CLOSE_DELAY=-1",
        "urdms.mdns=false",
        "urdms.beacon=false",
        "urdms.release-dir=target/test-release",
        "urdms.web-root=target/test-web"})
class BroadcastTest {
    @LocalServerPort int port;
    @Autowired TestRestTemplate rest;
    @Autowired DeviceRepository devices;
    final ObjectMapper json = new ObjectMapper();
    final HttpClient http = HttpClient.newHttpClient();

    private JsonNode call(HttpMethod m, String path, String token, Object body, int expect) throws Exception {
        HttpHeaders h = new HttpHeaders();
        h.setContentType(MediaType.APPLICATION_JSON);
        if (token != null) h.setBearerAuth(token);
        ResponseEntity<String> r = rest.exchange("http://localhost:" + port + path, m, new HttpEntity<>(body, h), String.class);
        assertEquals(expect, r.getStatusCode().value(), m + " " + path + " -> " + r.getBody());
        return r.getBody() == null || r.getBody().isBlank() ? null : json.readTree(r.getBody());
    }

    private String login(String u, String p) throws Exception {
        return call(HttpMethod.POST, "/api/auth/login", null, Map.of("username", u, "password", p), 200).get("token").asText();
    }

    /** Collects binary frames, text messages and the close code of one test WebSocket. */
    static final class Client implements WebSocket.Listener {
        final BlockingQueue<byte[]> frames = new LinkedBlockingQueue<>();
        final BlockingQueue<String> texts = new LinkedBlockingQueue<>();
        final CompletableFuture<Integer> closed = new CompletableFuture<>();
        final ByteArrayOutputStream bin = new ByteArrayOutputStream();
        final StringBuilder txt = new StringBuilder();
        WebSocket ws;

        @Override public CompletionStage<?> onBinary(WebSocket w, ByteBuffer data, boolean last) {
            byte[] b = new byte[data.remaining()];
            data.get(b);
            bin.writeBytes(b);
            if (last) { frames.add(bin.toByteArray()); bin.reset(); }
            w.request(1);
            return null;
        }
        @Override public CompletionStage<?> onText(WebSocket w, CharSequence data, boolean last) {
            txt.append(data);
            if (last) { texts.add(txt.toString()); txt.setLength(0); }
            w.request(1);
            return null;
        }
        @Override public CompletionStage<?> onClose(WebSocket w, int code, String reason) { closed.complete(code); return null; }
        @Override public void onError(WebSocket w, Throwable t) { closed.complete(-1); }
    }

    private Client open(String query) throws Exception {
        Client c = new Client();
        c.ws = http.newWebSocketBuilder().buildAsync(URI.create("ws://localhost:" + port + query), c).get(10, TimeUnit.SECONDS);
        return c;
    }

    private static byte[] frame(int seq, byte[] jpeg) {
        ByteBuffer b = ByteBuffer.allocate(16 + jpeg.length);
        b.put((byte) 'U').put((byte) 'B').put((byte) 1).put((byte) 0).putInt(seq).putLong(System.currentTimeMillis()).put(jpeg);
        return b.array();
    }

    private Device device(String name, String lab, String token) {
        Device d = new Device();
        d.name = name; d.hostname = name; d.platform = "windows"; d.lab = lab;
        d.tokenHash = Tokens.sha256(token);
        return devices.save(d);
    }

    @Test
    void broadcastReachesViewersAndIsAudited() throws Exception {
        String admin = login("admin", "admin123");
        call(HttpMethod.POST, "/api/users", admin, Map.of("username", "op1", "password", "password1", "role", "OPERATOR"), 200);
        call(HttpMethod.POST, "/api/users", admin, Map.of("username", "adm1", "password", "password1", "role", "ADMIN"), 200);
        String operator = login("op1", "password1");
        String admin2 = login("adm1", "password1");
        JsonNode lab = call(HttpMethod.POST, "/api/labs", admin, Map.of("name", "Lab B", "rows", 2, "seats", 2), 200);
        device("pc-b1", "Lab B", "tok-b1");
        device("pc-c1", "Lab C", "tok-c1");

        assertFalse(call(HttpMethod.GET, "/api/broadcast", operator, null, 200).get("active").asBoolean());
        call(HttpMethod.POST, "/api/broadcast/start", operator, Map.of(), 403); // operators cannot share to the lab
        // no broadcast: sockets are refused
        assertEquals(4004, open("/ws/broadcast?token=" + operator).closed.get(10, TimeUnit.SECONDS));

        // an agent that is online when the broadcast starts is told to open its viewer
        Client agentMain = open("/ws/agent?token=tok-b1");
        Thread.sleep(500);
        JsonNode st = call(HttpMethod.POST, "/api/broadcast/start", admin, Map.of("labId", lab.get("id").asLong(), "lock", true), 200);
        String id = st.get("id").asText(), key = st.get("key").asText();
        assertEquals("Lab B", st.get("lab").asText());
        String startMsg = null;
        for (int i = 0; i < 20 && startMsg == null; i++) {
            String t = agentMain.texts.poll(1, TimeUnit.SECONDS);
            if (t != null && t.contains("broadcast_start")) startMsg = t;
        }
        assertNotNull(startMsg, "agent got broadcast_start");
        assertEquals(id, json.readTree(startMsg).get("id").asText());
        // another admin cannot take over a running broadcast
        call(HttpMethod.POST, "/api/broadcast/start", admin2, Map.of(), 409);

        // a wrong key is refused; the right one becomes the sender
        assertEquals(1008, open("/ws/broadcast?id=" + id + "&key=nope").closed.get(10, TimeUnit.SECONDS));
        Client sender = open("/ws/broadcast?id=" + id + "&key=" + key);
        // a PC in another lab is not let in; one in the lab and a console are
        assertEquals(1008, open("/ws/broadcast?device=tok-c1&id=" + id).closed.get(10, TimeUnit.SECONDS));
        Client pc = open("/ws/broadcast?device=tok-b1&id=" + id);
        Client console = open("/ws/broadcast?token=" + operator);
        Thread.sleep(300);

        byte[] jpeg = new byte[200_000]; // bigger than one WebSocket frame buffer
        new java.util.Random(1).nextBytes(jpeg);
        byte[] f1 = frame(1, jpeg);
        sender.ws.sendBinary(ByteBuffer.wrap(f1), true).get(10, TimeUnit.SECONDS);
        assertArrayEquals(f1, pc.frames.poll(10, TimeUnit.SECONDS), "agent viewer got the frame");
        assertArrayEquals(f1, console.frames.poll(10, TimeUnit.SECONDS), "console viewer got the frame");
        sender.ws.sendBinary(ByteBuffer.wrap(new byte[]{1, 2, 3}), true).get(); // junk is ignored
        // a late viewer gets the current picture immediately
        Client late = open("/ws/broadcast?token=" + admin);
        assertArrayEquals(f1, late.frames.poll(10, TimeUnit.SECONDS));

        JsonNode status = call(HttpMethod.GET, "/api/broadcast", admin, null, 200);
        assertTrue(status.get("active").asBoolean());
        assertTrue(status.get("senderConnected").asBoolean());
        assertEquals(3, status.get("viewers").asInt());
        assertEquals(1, status.get("agents").asInt());
        assertEquals(1, status.get("framesIn").asInt());
        assertTrue(status.has("viewerList"));
        assertFalse(call(HttpMethod.GET, "/api/broadcast", operator, null, 200).has("viewerList"));

        // stop: viewers and sender are closed, the agent is told, and both ends are audited
        call(HttpMethod.POST, "/api/broadcast/stop", admin, null, 200);
        assertEquals(4000, pc.closed.get(10, TimeUnit.SECONDS));
        assertEquals(4000, sender.closed.get(10, TimeUnit.SECONDS));
        boolean stopSeen = false;
        for (int i = 0; i < 20 && !stopSeen; i++) {
            String t = agentMain.texts.poll(1, TimeUnit.SECONDS);
            stopSeen = t != null && t.contains("broadcast_stop");
        }
        assertTrue(stopSeen, "agent got broadcast_stop");
        String audit = call(HttpMethod.GET, "/api/audit", admin, null, 200).toString();
        assertTrue(audit.contains("BROADCAST_START") && audit.contains("BROADCAST_STOP"), audit);
        assertFalse(call(HttpMethod.GET, "/api/broadcast", admin, null, 200).get("active").asBoolean());
        agentMain.ws.abort();
    }

    @Test
    void agentJoiningLateIsInvited() throws Exception {
        String admin = login("admin", "admin123");
        device("pc-late", "Lab 1", "tok-late");
        call(HttpMethod.POST, "/api/broadcast/start", admin, Map.of(), 200); // all PCs
        try {
            Client agentMain = open("/ws/agent?token=tok-late");
            String startMsg = null;
            for (int i = 0; i < 20 && startMsg == null; i++) {
                String t = agentMain.texts.poll(1, TimeUnit.SECONDS);
                if (t != null && t.contains("broadcast_start")) startMsg = t;
            }
            assertNotNull(startMsg);
            assertTrue(json.readTree(startMsg).get("lock").asBoolean(), "locked full screen is the default");
            agentMain.ws.abort();
        } finally {
            call(HttpMethod.POST, "/api/broadcast/stop", admin, null, 200);
        }
    }

    private String waitFor(Client c, String what) throws Exception {
        for (int i = 0; i < 20; i++) {
            String t = c.texts.poll(1, TimeUnit.SECONDS);
            if (t != null && t.contains(what)) return t;
        }
        return null;
    }

    private JsonNode target(JsonNode status, long deviceId) {
        for (JsonNode t : status.get("targets")) if (t.get("deviceId").asLong() == deviceId) return t;
        return null;
    }

    @Test
    void pickedPcsStatesRetryAndExclusion() throws Exception {
        String admin = login("admin", "admin123");
        Device a = device("pick-a", "Lab P", "tok-pa");
        Device b = device("pick-b", "Lab P", "tok-pb");
        Device own = device("pick-own", "Lab P", "tok-own");
        Device phone = device("pick-phone", "Lab P", "tok-phone");
        phone.platform = "android";
        devices.save(phone);
        Client mainA = open("/ws/agent?token=tok-pa");
        Client mainOwn = open("/ws/agent?token=tok-own");
        Thread.sleep(500);
        JsonNode st = call(HttpMethod.POST, "/api/broadcast/start", admin, Map.of(
                "deviceIds", java.util.List.of(a.id, b.id, own.id, phone.id), "exclude", java.util.List.of(own.id), "lock", false), 200);
        try {
            String id = st.get("id").asText(), key = st.get("key").asText();
            assertEquals(4, st.get("picked").asInt());
            assertNotNull(waitFor(mainA, "broadcast_start"), "picked PC is invited");
            assertNull(waitFor(mainOwn, "broadcast_start"), "the sharing admin's own PC is left out");

            JsonNode s1 = call(HttpMethod.GET, "/api/broadcast", admin, null, 200);
            assertEquals(2, s1.get("targets").size(), "own PC and the phone are not targets: " + s1);
            assertEquals("connecting", target(s1, a.id).get("state").asText());
            assertEquals("offline", target(s1, b.id).get("state").asText());

            // a viewer of an older broadcast is turned away; the current one is let in and watches
            assertEquals(4000, open("/ws/broadcast?device=tok-pa&id=old").closed.get(10, TimeUnit.SECONDS));
            Client sender = open("/ws/broadcast?id=" + id + "&key=" + key);
            Client pc = open("/ws/broadcast?device=tok-pa&id=" + id);
            Thread.sleep(300);
            sender.ws.sendBinary(ByteBuffer.wrap(frame(1, new byte[100])), true).get(10, TimeUnit.SECONDS);
            assertNotNull(pc.frames.poll(10, TimeUnit.SECONDS));
            pc.ws.sendText("{\"type\":\"stats\",\"fps\":2.5,\"latencyMs\":120,\"frames\":1}", true).get();
            Thread.sleep(300);
            JsonNode s2 = call(HttpMethod.GET, "/api/broadcast", admin, null, 200);
            assertEquals("watching", target(s2, a.id).get("state").asText(), s2.toString());

            // the student closes the window: shown as closed, a retry asks the PC to open it again
            pc.ws.sendClose(4010, "closed by user").get(10, TimeUnit.SECONDS);
            Thread.sleep(500);
            assertEquals("closed", target(call(HttpMethod.GET, "/api/broadcast", admin, null, 200), a.id).get("state").asText());
            mainA.texts.clear();
            JsonNode s3 = call(HttpMethod.POST, "/api/broadcast/retry", admin, Map.of("deviceId", a.id), 200);
            assertEquals("connecting", target(s3, a.id).get("state").asText());
            assertNotNull(waitFor(mainA, "broadcast_start"), "retry re-invites the PC");
            call(HttpMethod.POST, "/api/broadcast/retry", admin, Map.of("deviceId", b.id), 409); // offline
            call(HttpMethod.POST, "/api/broadcast/retry", admin, Map.of("deviceId", own.id), 409); // excluded
        } finally {
            call(HttpMethod.POST, "/api/broadcast/stop", admin, null, 200);
            mainA.ws.abort();
            mainOwn.ws.abort();
        }
    }
}
