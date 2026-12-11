package com.urdms.server;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.domain.AuditEntryRepository;
import com.urdms.server.domain.Device;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.service.Tokens;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.client.TestRestTemplate;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.*;

import java.util.Map;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT, properties = {
        "spring.datasource.url=jdbc:h2:mem:urdms-tamper-test;DB_CLOSE_DELAY=-1",
        "urdms.mdns=false",
        "urdms.release-dir=target/test-release-tamper",
        "urdms.web-root=target/test-web-tamper"})
class TamperProtectionTest {
    @LocalServerPort int port;
    @Autowired TestRestTemplate rest;
    @Autowired DeviceRepository devices;
    @Autowired AuditEntryRepository auditRepo;
    final ObjectMapper json = new ObjectMapper();

    private String url(String p) { return "http://localhost:" + port + p; }

    private JsonNode call(HttpMethod m, String path, String token, Object body, int expect) throws Exception {
        HttpHeaders h = new HttpHeaders();
        h.setContentType(MediaType.APPLICATION_JSON);
        if (token != null) h.setBearerAuth(token);
        ResponseEntity<String> r = rest.exchange(url(path), m, new HttpEntity<>(body, h), String.class);
        assertEquals(expect, r.getStatusCode().value(), path + " -> " + r.getBody());
        return r.getBody() == null || r.getBody().isBlank() ? null : json.readTree(r.getBody());
    }

    @Test
    void pbkdf2RoundTrip() {
        String hash = Tokens.hashUninstallPassword("LabAdmin#2026");
        assertTrue(hash.startsWith("urdms-pbkdf2$"));
        assertTrue(Tokens.verifyUninstallPassword("LabAdmin#2026", hash));
        assertFalse(Tokens.verifyUninstallPassword("wrong", hash));
        assertFalse(Tokens.verifyUninstallPassword("", hash));
        assertFalse(Tokens.verifyUninstallPassword("LabAdmin#2026", "bad$hash"));
    }

    @Test
    void setVerifyRateLimitAndClearUninstallPassword() throws Exception {
        String admin = call(HttpMethod.POST, "/api/auth/login", null,
                Map.of("username", "admin", "password", "admin123"), 200).get("token").asText();

        call(HttpMethod.POST, "/api/users", admin,
                Map.of("username", "op1", "password", "password1", "role", "OPERATOR"), 200);
        call(HttpMethod.POST, "/api/users", admin,
                Map.of("username", "student1", "password", "password1", "role", "USER"), 200);
        String opToken = call(HttpMethod.POST, "/api/auth/login", null,
                Map.of("username", "op1", "password", "password1"), 200).get("token").asText();
        String userToken = call(HttpMethod.POST, "/api/auth/login", null,
                Map.of("username", "student1", "password", "password1"), 200).get("token").asText();

        String deviceToken = Tokens.newDeviceToken();
        Device d = new Device();
        d.name = "LabPC-01";
        d.hostname = "LabPC-01";
        d.platform = "windows";
        d.ownerUsername = "student1";
        d.tokenHash = Tokens.sha256(deviceToken);
        d = devices.save(d);

        // Initially not protected; short passwords rejected; non-admins forbidden
        assertFalse(call(HttpMethod.GET, "/api/devices/" + d.id, admin, null, 200).path("tamperProtected").asBoolean());
        call(HttpMethod.PUT, "/api/devices/" + d.id + "/tamper-protection", admin, Map.of("password", "123"), 400);
        call(HttpMethod.PUT, "/api/devices/" + d.id + "/tamper-protection", opToken, Map.of("password", "secret123"), 403);
        call(HttpMethod.PUT, "/api/devices/" + d.id + "/tamper-protection", userToken, Map.of("password", "secret123"), 403);

        // Admin sets per-PC uninstall password; hash is never leaked in /api/devices/{id}
        JsonNode updated = call(HttpMethod.PUT, "/api/devices/" + d.id + "/tamper-protection",
                admin, Map.of("password", "LabSecret99"), 200);
        assertTrue(updated.path("tamperProtected").asBoolean());
        assertTrue(updated.path("uninstallPasswordHash").isMissingNode());

        // Agent tamper-config rejects bad tokens and serves hash to owning device token
        call(HttpMethod.GET, "/api/agents/tamper-config", "wrong-device-token", null, 401);
        JsonNode cfg = call(HttpMethod.GET, "/api/agents/tamper-config", deviceToken, null, 200);
        assertTrue(cfg.path("tamperProtected").asBoolean());
        assertTrue(cfg.path("uninstallHash").asText().startsWith("urdms-pbkdf2$"));

        // Verify password succeeds on match and fails on mismatch
        JsonNode okRes = call(HttpMethod.POST, "/api/agents/verify-uninstall", deviceToken, Map.of("password", "LabSecret99"), 200);
        assertTrue(okRes.path("ok").asBoolean());
        assertTrue(okRes.path("protected").asBoolean());

        for (int i = 0; i < 10; i++) {
            JsonNode deny = call(HttpMethod.POST, "/api/agents/verify-uninstall", deviceToken, Map.of("password", "wrong" + i), 403);
            assertFalse(deny.path("ok").asBoolean());
        }
        // 11th failure triggers rate limiting
        call(HttpMethod.POST, "/api/agents/verify-uninstall", deviceToken, Map.of("password", "wrong10"), 429);

        // Admin clears uninstall password
        JsonNode cleared = call(HttpMethod.PUT, "/api/devices/" + d.id + "/tamper-protection",
                admin, Map.of("password", ""), 200);
        assertFalse(cleared.path("tamperProtected").asBoolean());
        assertTrue(auditRepo.findAll().stream().anyMatch(e -> "UNINSTALL_PASSWORD_SET".equals(e.action)));
        assertTrue(auditRepo.findAll().stream().anyMatch(e -> "UNINSTALL_VERIFIED".equals(e.action)));
        assertTrue(auditRepo.findAll().stream().anyMatch(e -> "UNINSTALL_DENIED".equals(e.action)));
        assertTrue(auditRepo.findAll().stream().anyMatch(e -> "UNINSTALL_PASSWORD_CLEARED".equals(e.action)));
    }
}
