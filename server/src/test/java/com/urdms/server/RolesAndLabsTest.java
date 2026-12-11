package com.urdms.server;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.domain.Device;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.domain.Role;
import com.urdms.server.security.UserPrincipal;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.client.TestRestTemplate;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.*;

import java.util.Map;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT, properties = {
        "spring.datasource.url=jdbc:h2:mem:urdms-test;DB_CLOSE_DELAY=-1",
        "urdms.mdns=false",
        "urdms.release-dir=target/test-release",
        "urdms.web-root=target/test-web"})
class RolesAndLabsTest {
    @LocalServerPort int port;
    @Autowired TestRestTemplate rest;
    @Autowired DeviceRepository devices;
    final ObjectMapper json = new ObjectMapper();

    @Test
    void principalRules() {
        var admin = new UserPrincipal("a", Role.ADMIN);
        var viewer = new UserPrincipal("v", Role.VIEWER);
        var user = new UserPrincipal("u", Role.USER);
        assertTrue(admin.atLeast(Role.OPERATOR));
        assertTrue(viewer.atLeast(Role.VIEWER));
        assertFalse(viewer.atLeast(Role.OPERATOR));
        assertFalse(user.atLeast(Role.VIEWER));
        assertTrue(viewer.canSee("someone-else"));
        assertTrue(user.canSee("U"));
        assertFalse(user.canSee("other"));
        assertFalse(user.canSee(null));
    }

    private String url(String p) { return "http://localhost:" + port + p; }

    private JsonNode call(HttpMethod m, String path, String token, Object body, int expect) throws Exception {
        HttpHeaders h = new HttpHeaders();
        h.setContentType(MediaType.APPLICATION_JSON);
        if (token != null) h.setBearerAuth(token);
        ResponseEntity<String> r = rest.exchange(url(path), m, new HttpEntity<>(body, h), String.class);
        assertEquals(expect, r.getStatusCode().value(), path + " -> " + r.getBody());
        return r.getBody() == null || r.getBody().isBlank() ? null : json.readTree(r.getBody());
    }

    private String login(String u, String p) throws Exception {
        return call(HttpMethod.POST, "/api/auth/login", null, Map.of("username", u, "password", p), 200).get("token").asText();
    }

    @Test
    void rolesLabsAndOwnership() throws Exception {
        String admin = login("admin", "admin123");

        // users: a viewer and a client
        call(HttpMethod.POST, "/api/users", admin, Map.of("username", "vera", "password", "password1", "role", "VIEWER"), 200);
        JsonNode client = call(HttpMethod.POST, "/api/users", admin, Map.of("username", "carl", "password", "password1", "role", "USER"), 200);

        Device mine = newDevice("pc-mine"), other = newDevice("pc-other");

        // lab + seat management
        JsonNode lab = call(HttpMethod.POST, "/api/labs", admin, Map.of("name", "Physics", "rows", 3, "seats", 4), 200);
        long labId = lab.get("id").asLong();
        call(HttpMethod.POST, "/api/labs/" + labId + "/assign", admin, Map.of("deviceId", mine.id, "row", 1, "col", 2), 200);
        call(HttpMethod.POST, "/api/labs/" + labId + "/assign", admin, Map.of("deviceId", other.id, "row", 1, "col", 2), 200); // swaps
        call(HttpMethod.POST, "/api/labs/" + labId + "/assign", admin, Map.of("deviceId", other.id, "row", 9, "col", 1), 400);
        assertNull(devices.findById(mine.id).orElseThrow().seatRow); // mine was displaced
        assertEquals(1, devices.findById(other.id).orElseThrow().seatRow);
        call(HttpMethod.PUT, "/api/labs/" + labId, admin, Map.of("name", "Physics Lab", "rows", 3, "seats", 4), 200);
        assertEquals("Physics Lab", devices.findById(other.id).orElseThrow().lab);
        call(HttpMethod.PUT, "/api/labs/" + labId, admin, Map.of("rows", 3, "seats", 1), 409); // seat col 2 would vanish
        call(HttpMethod.PUT, "/api/labs/" + labId, admin, Map.of("rows", 3, "seats", 1, "force", true), 200);

        // assignment
        call(HttpMethod.PUT, "/api/users/" + client.get("id").asLong() + "/devices", admin, Map.of("deviceIds", java.util.List.of(mine.id)), 200);

        String viewer = login("vera", "password1");
        String carl = login("carl", "password1");

        // admin and viewer see every PC; the client only the assigned one
        assertTrue(call(HttpMethod.GET, "/api/devices", admin, null, 200).size() >= 2);
        assertTrue(call(HttpMethod.GET, "/api/devices", viewer, null, 200).size() >= 2);
        JsonNode own = call(HttpMethod.GET, "/api/devices", carl, null, 200);
        assertEquals(1, own.size());
        assertEquals(mine.id, own.get(0).get("id").asLong());
        call(HttpMethod.GET, "/api/devices/" + other.id, carl, null, 404);
        call(HttpMethod.GET, "/api/devices/" + mine.id, carl, null, 200);

        // the client can reach nothing else
        for (String p : new String[]{"/api/labs", "/api/users", "/api/audit", "/api/catalog", "/api/requests", "/api/analytics", "/api/reports/summary"})
            call(HttpMethod.GET, p, carl, null, 403);
        call(HttpMethod.POST, "/api/devices/" + mine.id + "/commands", carl, Map.of("action", "lock"), 403);
        call(HttpMethod.PUT, "/api/devices/" + mine.id, carl, Map.of("name", "x"), 403);

        // the viewer cannot control or manage
        call(HttpMethod.POST, "/api/devices/" + mine.id + "/commands", viewer, Map.of("action", "lock"), 403);
        call(HttpMethod.GET, "/api/requests", viewer, null, 403);
        call(HttpMethod.POST, "/api/labs", viewer, Map.of("name", "Nope"), 403);
        call(HttpMethod.GET, "/api/users", viewer, null, 403);
        call(HttpMethod.GET, "/api/analytics", viewer, null, 200);

        // role change takes effect immediately, without a new token
        call(HttpMethod.PUT, "/api/users/" + client.get("id").asLong(), admin, Map.of("role", "VIEWER"), 200);
        assertTrue(call(HttpMethod.GET, "/api/devices", carl, null, 200).size() >= 2);
        // deleting the lab leaves PCs unassigned
        call(HttpMethod.DELETE, "/api/labs/" + labId, admin, null, 200);
        assertNull(devices.findById(other.id).orElseThrow().lab);
    }

    private Device newDevice(String name) {
        Device d = new Device();
        d.name = name; d.hostname = name; d.platform = "windows";
        d.tokenHash = java.util.UUID.randomUUID().toString();
        return devices.save(d);
    }
}
