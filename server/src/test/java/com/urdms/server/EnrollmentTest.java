package com.urdms.server;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.client.TestRestTemplate;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.*;

import java.util.Map;

import static org.junit.jupiter.api.Assertions.*;

/** LAN enrollment: an unpaired PC asks to join, an admin approves, the PC receives its token exactly once. */
@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT, properties = {
        "spring.datasource.url=jdbc:h2:mem:urdms-enroll;DB_CLOSE_DELAY=-1",
        "urdms.mdns=false",
        "urdms.beacon=false",
        "urdms.release-dir=target/test-release",
        "urdms.web-root=target/test-web"})
class EnrollmentTest {
    @LocalServerPort int port;
    @Autowired TestRestTemplate rest;
    final ObjectMapper json = new ObjectMapper();

    private JsonNode call(HttpMethod m, String path, String token, Object body, int expect) throws Exception {
        HttpHeaders h = new HttpHeaders();
        h.setContentType(MediaType.APPLICATION_JSON);
        if (token != null) h.setBearerAuth(token);
        ResponseEntity<String> r = rest.exchange("http://localhost:" + port + path, m, new HttpEntity<>(body, h), String.class);
        assertEquals(expect, r.getStatusCode().value(), path + " -> " + r.getBody());
        return r.getBody() == null || r.getBody().isBlank() ? null : json.readTree(r.getBody());
    }

    @Test
    void approveFlow() throws Exception {
        String admin = call(HttpMethod.POST, "/api/auth/login", null, Map.of("username", "admin", "password", "admin123"), 200).get("token").asText();

        JsonNode req = call(HttpMethod.POST, "/api/agents/enroll-request", null, Map.of("hostname", "PC-LAN-01", "platform", "windows"), 200);
        String id = req.get("requestId").asText(), secret = req.get("secret").asText();

        // the same PC asking again reuses its entry
        assertEquals(id, call(HttpMethod.POST, "/api/agents/enroll-request", null, Map.of("hostname", "PC-LAN-01", "platform", "windows"), 200).get("requestId").asText());

        assertEquals("pending", call(HttpMethod.GET, "/api/agents/enroll-status?id=" + id + "&secret=" + secret, null, null, 200).get("status").asText());
        // wrong secret learns nothing
        assertEquals("expired", call(HttpMethod.GET, "/api/agents/enroll-status?id=" + id + "&secret=nope", null, null, 200).get("status").asText());

        // only an admin sees and decides on the list
        call(HttpMethod.GET, "/api/enrollments", null, null, 401);
        JsonNode list = call(HttpMethod.GET, "/api/enrollments", admin, null, 200);
        assertEquals(1, list.size());
        assertEquals("PC-LAN-01", list.get(0).get("hostname").asText());

        call(HttpMethod.POST, "/api/enrollments/" + id + "/approve", admin, Map.of("lab", "Lab LAN", "seatRow", 1, "seatCol", 2), 200);

        JsonNode done = call(HttpMethod.GET, "/api/agents/enroll-status?id=" + id + "&secret=" + secret, null, null, 200);
        assertEquals("approved", done.get("status").asText());
        assertFalse(done.get("token").asText().isBlank());
        // a server only confirms tokens it issued (agents use this before moving to a new LAN address)
        assertTrue(call(HttpMethod.POST, "/api/agents/check", null, Map.of("token", done.get("token").asText()), 200).get("known").asBoolean());
        assertFalse(call(HttpMethod.POST, "/api/agents/check", null, Map.of("token", "not-a-token"), 200).get("known").asBoolean());
        // the token is handed over once
        assertEquals("expired", call(HttpMethod.GET, "/api/agents/enroll-status?id=" + id + "&secret=" + secret, null, null, 200).get("status").asText());

        JsonNode devices = call(HttpMethod.GET, "/api/devices", admin, null, 200);
        boolean found = false;
        for (JsonNode d : devices) found |= "PC-LAN-01".equals(d.path("hostname").asText()) && "Lab LAN".equals(d.path("lab").asText());
        assertTrue(found, "approved PC is in the device list");
    }

    @Test
    void rejectFlow() throws Exception {
        String admin = call(HttpMethod.POST, "/api/auth/login", null, Map.of("username", "admin", "password", "admin123"), 200).get("token").asText();
        JsonNode req = call(HttpMethod.POST, "/api/agents/enroll-request", null, Map.of("hostname", "PC-LAN-02", "platform", "windows"), 200);
        String id = req.get("requestId").asText(), secret = req.get("secret").asText();
        call(HttpMethod.POST, "/api/enrollments/" + id + "/reject", admin, null, 200);
        assertEquals("rejected", call(HttpMethod.GET, "/api/agents/enroll-status?id=" + id + "&secret=" + secret, null, null, 200).get("status").asText());
    }
}
