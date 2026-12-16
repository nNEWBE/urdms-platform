package com.urdms.server;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.config.DataInitializer;
import com.urdms.server.domain.Role;
import com.urdms.server.domain.UserAccount;
import com.urdms.server.domain.UserAccountRepository;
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
        "spring.datasource.url=jdbc:h2:mem:urdms-super;DB_CLOSE_DELAY=-1",
        "urdms.mdns=false",
        "urdms.beacon=false",
        "urdms.release-dir=target/test-release",
        "urdms.web-root=target/test-web"})
class SuperAdminTest {
    @LocalServerPort int port;
    @Autowired TestRestTemplate rest;
    @Autowired UserAccountRepository users;
    @Autowired DataInitializer init;
    @Autowired org.springframework.jdbc.core.JdbcTemplate jdbc;
    final ObjectMapper json = new ObjectMapper();

    private JsonNode call(HttpMethod m, String path, String token, Object body, int expect) throws Exception {
        HttpHeaders h = new HttpHeaders();
        h.setContentType(MediaType.APPLICATION_JSON);
        if (token != null) h.setBearerAuth(token);
        ResponseEntity<String> r = rest.exchange("http://localhost:" + port + path, m, new HttpEntity<>(body, h), String.class);
        assertEquals(expect, r.getStatusCode().value(), m + " " + path + " -> " + r.getBody());
        return r.getBody() == null || r.getBody().isBlank() ? null : json.readTree(r.getBody());
    }

    private String login(String u, String p) throws Exception {
        JsonNode r = call(HttpMethod.POST, "/api/auth/login", null, Map.of("username", u, "password", p), 200);
        return r.get("token").asText();
    }

    private long create(String token, String name, String role, int expect) throws Exception {
        JsonNode r = call(HttpMethod.POST, "/api/users", token, Map.of("username", name, "password", "password1", "role", role), expect);
        return expect == 200 ? r.get("id").asLong() : -1;
    }

    @Test
    void hierarchy() {
        var sup = new UserPrincipal("s", Role.SUPER_ADMIN);
        var adm = new UserPrincipal("a", Role.ADMIN);
        for (Role r : Role.values()) assertTrue(sup.atLeast(r), "super admin >= " + r);
        assertTrue(adm.atLeast(Role.ADMIN));
        assertFalse(adm.atLeast(Role.SUPER_ADMIN));
        assertFalse(new UserPrincipal("o", Role.OPERATOR).atLeast(Role.ADMIN));
        assertTrue(sup.isStaff());
    }

    @Test
    void onlySuperAdminManagesAdmins() throws Exception {
        String sup = login("admin", "admin123");
        assertEquals("SUPER_ADMIN", call(HttpMethod.POST, "/api/auth/login", null,
                Map.of("username", "admin", "password", "admin123"), 200).get("role").asText(), "fresh install seeds a super admin");

        long adam = create(sup, "adam", "ADMIN", 200);
        long adam2 = create(sup, "adam2", "ADMIN", 200);
        String admin = login("adam", "password1");

        // an admin still creates operators, viewers and clients
        long op = create(admin, "otto", "OPERATOR", 200);
        create(admin, "vic", "VIEWER", 200);
        long client = create(admin, "cleo", "USER", 200);

        // ...but never admin-level accounts
        create(admin, "eve", "ADMIN", 403);
        create(admin, "eve2", "SUPER_ADMIN", 403);
        call(HttpMethod.PUT, "/api/users/" + op, admin, Map.of("role", "ADMIN"), 403);         // promote
        call(HttpMethod.PUT, "/api/users/" + op, admin, Map.of("role", "SUPER_ADMIN"), 403);
        call(HttpMethod.PUT, "/api/users/" + adam2, admin, Map.of("role", "OPERATOR"), 403);   // demote
        call(HttpMethod.PUT, "/api/users/" + adam2, admin, Map.of("password", "newpassword1"), 403); // reset password
        call(HttpMethod.DELETE, "/api/users/" + adam2, admin, null, 403);
        long supId = users.findByUsername("admin").orElseThrow().id;
        call(HttpMethod.DELETE, "/api/users/" + supId, admin, null, 403);
        call(HttpMethod.PUT, "/api/users/" + supId, admin, Map.of("role", "VIEWER"), 403);
        assertTrue(users.findByUsername("eve").isEmpty());
        assertEquals(Role.OPERATOR, users.findById(op).orElseThrow().role);

        // an admin may still manage non-admin accounts and change their own password
        call(HttpMethod.PUT, "/api/users/" + op, admin, Map.of("role", "VIEWER"), 200);
        call(HttpMethod.PUT, "/api/users/" + client, admin, Map.of("password", "otherpass1"), 200);
        call(HttpMethod.DELETE, "/api/users/" + client, admin, null, 200);
        call(HttpMethod.PUT, "/api/users/" + adam, admin, Map.of("password", "password2"), 200);
        admin = login("adam", "password2");

        // a super admin can do all of it
        call(HttpMethod.PUT, "/api/users/" + op, sup, Map.of("role", "ADMIN"), 200);
        assertEquals(Role.ADMIN, users.findById(op).orElseThrow().role);
        call(HttpMethod.PUT, "/api/users/" + adam2, sup, Map.of("password", "resetpass1"), 200);
        call(HttpMethod.PUT, "/api/users/" + adam2, sup, Map.of("role", "OPERATOR"), 200);
        call(HttpMethod.DELETE, "/api/users/" + op, sup, null, 200);
        long sue = create(sup, "sue", "SUPER_ADMIN", 200);
        call(HttpMethod.PUT, "/api/users/" + sue, sup, Map.of("role", "ADMIN"), 200);
        call(HttpMethod.DELETE, "/api/users/" + sue, sup, null, 200);
        // the last super admin cannot be removed or demoted (and nobody changes their own role)
        call(HttpMethod.PUT, "/api/users/" + supId, sup, Map.of("role", "ADMIN"), 400);

        // audit trail shows who did it
        JsonNode audit = call(HttpMethod.GET, "/api/audit", sup, null, 200);
        assertTrue(audit.toString().contains("USER_ROLE_CHANGED"));
    }

    @Test
    void superAdminPassesAdminOnlyEndpoints() throws Exception {
        String sup = login("admin", "admin123");
        call(HttpMethod.GET, "/api/users", sup, null, 200);
        call(HttpMethod.GET, "/api/audit", sup, null, 200);
        call(HttpMethod.GET, "/api/admin/system", sup, null, 200);
        call(HttpMethod.GET, "/api/share/admin/settings", sup, null, 200);
        JsonNode c = call(HttpMethod.POST, "/api/catalog", sup, Map.of("name", "Test App", "wingetId", "Test.App"), 200);
        call(HttpMethod.DELETE, "/api/catalog/" + c.get("id").asLong(), sup, null, 200);
        JsonNode b = call(HttpMethod.POST, "/api/blocklist", sup, Map.of("pattern", "sa-test", "label", "x"), 200);
        call(HttpMethod.DELETE, "/api/blocklist/" + b.get("id").asLong(), sup, null, 200);
        JsonNode lab = call(HttpMethod.POST, "/api/labs", sup, Map.of("name", "SA Lab", "rows", 2, "seats", 2), 200);
        call(HttpMethod.DELETE, "/api/labs/" + lab.get("id").asLong(), sup, null, 200);
        call(HttpMethod.GET, "/api/requests", sup, null, 200); // operator-level
        call(HttpMethod.POST, "/api/broadcast/start", sup, Map.of("lock", false), 200);
        call(HttpMethod.POST, "/api/broadcast/stop", sup, null, 200);
        // the console's role label comes from here
        assertEquals("SUPER_ADMIN", call(HttpMethod.GET, "/api/me", sup, null, 200).get("role").asText());
    }

    /** Installs from before SUPER_ADMIN: the seeded 'admin' (an ADMIN) becomes the super admin on the next start. */
    @Test
    void upgradePromotesSeededAdmin() {
        UserAccount a = users.findByUsername("admin").orElseThrow();
        var supers = users.findAll().stream().filter(u -> u.role == Role.SUPER_ADMIN).toList();
        try {
            supers.forEach(u -> { u.role = Role.ADMIN; users.save(u); });
            // older H2 databases have the role as a native ENUM without SUPER_ADMIN; the upgrade must widen it
            jdbc.execute("ALTER TABLE admin_users DROP CONSTRAINT IF EXISTS admin_users_role_check");
            jdbc.execute("ALTER TABLE admin_users ALTER COLUMN role SET DATA TYPE ENUM('ADMIN','OPERATOR','USER','VIEWER')");
            init.syncRoleConstraint();
            UserAccount other = new UserAccount();
            other.username = "older-admin";
            other.passwordHash = "x";
            other.role = Role.ADMIN;
            users.save(other);
            init.promoteSuperAdmin();
            assertEquals(Role.SUPER_ADMIN, users.findByUsername("admin").orElseThrow().role);
            assertEquals(Role.ADMIN, users.findByUsername("older-admin").orElseThrow().role);
            init.promoteSuperAdmin(); // idempotent: a super admin exists now
            assertEquals(1, users.findAll().stream().filter(u -> u.role == Role.SUPER_ADMIN).count());
            users.delete(users.findByUsername("older-admin").orElseThrow());
        } finally {
            supers.forEach(u -> { UserAccount x = users.findById(u.id).orElseThrow(); x.role = Role.SUPER_ADMIN; users.save(x); });
        }
        assertNotNull(a.id);
    }
}
