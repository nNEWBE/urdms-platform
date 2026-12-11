package com.urdms.server;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.client.TestRestTemplate;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.*;

import java.security.MessageDigest;
import java.util.HexFormat;
import java.util.Map;
import java.util.Random;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT, properties = {
        "spring.datasource.url=jdbc:h2:mem:urdms-share-test;DB_CLOSE_DELAY=-1",
        "urdms.mdns=false",
        "urdms.release-dir=target/test-release2",
        "urdms.share-dir=target/test-share",
        "urdms.web-root=target/test-web"})
class ShareTest {
    @LocalServerPort int port;
    @Autowired TestRestTemplate rest;
    final ObjectMapper json = new ObjectMapper();

    private String url(String p) { return "http://localhost:" + port + p; }

    private ResponseEntity<String> raw(HttpMethod m, String path, String token, Object body, MediaType type) {
        HttpHeaders h = new HttpHeaders();
        h.setContentType(type);
        if (token != null) h.setBearerAuth(token);
        return rest.exchange(url(path), m, new HttpEntity<>(body, h), String.class);
    }

    private JsonNode call(HttpMethod m, String path, String token, Object body, int expect) throws Exception {
        ResponseEntity<String> r = raw(m, path, token, body, MediaType.APPLICATION_JSON);
        assertEquals(expect, r.getStatusCode().value(), path + " -> " + r.getBody());
        return r.getBody() == null || r.getBody().isBlank() ? null : json.readTree(r.getBody());
    }

    private String login(String u, String p) throws Exception {
        return call(HttpMethod.POST, "/api/auth/login", null, Map.of("username", u, "password", p), 200).get("token").asText();
    }

    @Test
    void relayLinkQuotaAndClassFeatures() throws Exception {
        String admin = login("admin", "admin123");
        call(HttpMethod.POST, "/api/users", admin, Map.of("username", "amy", "password", "password1", "role", "USER"), 200);
        call(HttpMethod.POST, "/api/users", admin, Map.of("username", "ben", "password", "password1", "role", "USER"), 200);
        String amy = login("amy", "password1"), ben = login("ben", "password1");

        // 2.5 MiB file = 3 chunks, uploaded out of order, then verified
        byte[] data = new byte[2_621_440];
        new Random(7).nextBytes(data);
        String sha = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(data));
        JsonNode init = call(HttpMethod.POST, "/api/share/relay", amy, Map.of("name", "..\\evil/report.exe", "size", data.length, "sha256", sha, "toUser", "ben"), 200);
        String id = init.get("id").asText();
        assertEquals("report.exe", init.get("name").asText());
        assertTrue(init.get("risky").asBoolean());
        int chunk = init.get("chunk").asInt();
        for (int i : new int[]{2, 0, 1}) {
            int off = i * chunk, len = Math.min(chunk, data.length - off);
            byte[] part = java.util.Arrays.copyOfRange(data, off, off + len);
            assertEquals(200, raw(HttpMethod.PUT, "/api/share/relay/" + id + "/chunk?offset=" + off, amy, part, MediaType.APPLICATION_OCTET_STREAM).getStatusCode().value());
        }
        assertEquals(409, raw(HttpMethod.PUT, "/api/share/relay/" + id + "/chunk?offset=0", ben, new byte[chunk], MediaType.APPLICATION_OCTET_STREAM).getStatusCode().value() == 403 ? 409 : 0);
        call(HttpMethod.POST, "/api/share/relay/" + id + "/complete", amy, null, 200);
        assertEquals(1, call(HttpMethod.GET, "/api/share/relay/inbox", ben, null, 200).size());
        ResponseEntity<byte[]> dl = rest.exchange(url("/api/share/relay/" + id + "/download"), HttpMethod.GET,
                new HttpEntity<>(authOnly(ben)), byte[].class);
        assertArrayEquals(data, dl.getBody());
        // a third person cannot read it
        call(HttpMethod.POST, "/api/users", admin, Map.of("username", "cat", "password", "password1", "role", "USER"), 200);
        call(HttpMethod.GET, "/api/share/relay/" + id + "/download", login("cat", "password1"), null, 403);

        // a corrupted upload is rejected
        JsonNode bad = call(HttpMethod.POST, "/api/share/relay", amy, Map.of("name", "a.txt", "size", 10, "sha256", "00".repeat(32), "toUser", "ben"), 200);
        raw(HttpMethod.PUT, "/api/share/relay/" + bad.get("id").asText() + "/chunk?offset=0", amy, new byte[10], MediaType.APPLICATION_OCTET_STREAM);
        call(HttpMethod.POST, "/api/share/relay/" + bad.get("id").asText() + "/complete", amy, null, 422);

        // public link works without login, with warning page
        JsonNode lk = call(HttpMethod.POST, "/api/share/relay", amy, Map.of("name", "notes.txt", "size", 5, "link", true), 200);
        String lid = lk.get("id").asText(), tok = lk.get("linkToken").asText();
        raw(HttpMethod.PUT, "/api/share/relay/" + lid + "/chunk?offset=0", amy, "hello".getBytes(), MediaType.APPLICATION_OCTET_STREAM);
        call(HttpMethod.POST, "/api/share/relay/" + lid + "/complete", amy, null, 200);
        ResponseEntity<String> page = rest.getForEntity(url("/s/" + tok), String.class);
        assertEquals(200, page.getStatusCode().value());
        assertTrue(page.getBody().contains("notes.txt"));
        assertEquals("hello", rest.getForEntity(url("/s/" + tok + "/download"), String.class).getBody());
        assertEquals(404, rest.getForEntity(url("/s/not-a-token/download"), String.class).getStatusCode().value());

        // admin switch + quota + size limit
        call(HttpMethod.PUT, "/api/share/admin/settings", amy, Map.of("enabled", true), 403);
        call(HttpMethod.PUT, "/api/share/admin/settings", admin, Map.of("enabled", true, "relayEnabled", true, "linksEnabled", true, "maxFileMb", 1, "quotaMb", 3, "defaultExpiryHours", 24, "maxExpiryHours", 48), 200);
        call(HttpMethod.POST, "/api/share/relay", amy, Map.of("name", "big.bin", "size", 2 * 1048576, "toUser", "ben"), 413);
        call(HttpMethod.PUT, "/api/share/admin/settings", admin, Map.of("enabled", false, "relayEnabled", true, "linksEnabled", true, "maxFileMb", 500, "quotaMb", 1024, "defaultExpiryHours", 24, "maxExpiryHours", 48), 200);
        call(HttpMethod.POST, "/api/share/relay", amy, Map.of("name", "x.txt", "size", 5, "toUser", "ben"), 503);
        call(HttpMethod.PUT, "/api/share/admin/settings", admin, Map.of("enabled", true, "relayEnabled", true, "linksEnabled", true, "maxFileMb", 500, "quotaMb", 1024, "defaultExpiryHours", 24, "maxExpiryHours", 48), 200);

        // teacher audit visibility; students are blocked from it
        assertTrue(call(HttpMethod.GET, "/api/share/admin/log", admin, null, 200).size() >= 2);
        call(HttpMethod.GET, "/api/share/admin/log", amy, null, 403);

        // notices: teacher posts, student reads, student cannot post
        call(HttpMethod.POST, "/api/class/notices", amy, Map.of("title", "x"), 403);
        call(HttpMethod.POST, "/api/class/notices", admin, Map.of("title", "Lab closed Friday", "body", "Maintenance"), 200);
        assertEquals("Lab closed Friday", call(HttpMethod.GET, "/api/class/notices", amy, null, 200).get(0).get("title").asText());

        // assignment + hand-in (late flag), teacher inbox
        JsonNode a = call(HttpMethod.POST, "/api/class/assignments", admin, Map.of("title", "Lab 1", "description", "d", "dueAt", "2020-01-01T00:00:00Z"), 200);
        org.springframework.util.LinkedMultiValueMap<String, Object> form = new org.springframework.util.LinkedMultiValueMap<>();
        form.add("file", new org.springframework.core.io.ByteArrayResource("answer".getBytes()) { @Override public String getFilename() { return "lab1.txt"; } });
        HttpHeaders mh = new HttpHeaders();
        mh.setContentType(MediaType.MULTIPART_FORM_DATA);
        mh.setBearerAuth(amy);
        ResponseEntity<String> sub = rest.exchange(url("/api/class/assignments/" + a.get("id").asLong() + "/submit"), HttpMethod.POST, new HttpEntity<>(form, mh), String.class);
        assertEquals(200, sub.getStatusCode().value(), sub.getBody());
        assertTrue(json.readTree(sub.getBody()).get("late").asBoolean());
        assertEquals(1, call(HttpMethod.GET, "/api/class/assignments/" + a.get("id").asLong() + "/submissions", admin, null, 200).size());
        call(HttpMethod.GET, "/api/class/assignments/" + a.get("id").asLong() + "/submissions", amy, null, 403);

        // help request pings staff and is limited
        call(HttpMethod.POST, "/api/class/help", amy, Map.of("message", "stuck on lab 1", "place", "Lab A seat 3"), 200);
        assertEquals(1, call(HttpMethod.GET, "/api/class/help", admin, null, 200).size());
        assertEquals(1, call(HttpMethod.GET, "/api/class/help", amy, null, 200).size());
        assertEquals(0, call(HttpMethod.GET, "/api/class/help", ben, null, 200).size());

        // timetable validation
        call(HttpMethod.POST, "/api/class/timetable", admin, Map.of("title", "Networks", "dayOfWeek", 2, "startTime", "09:00", "endTime", "10:30", "room", "Lab B"), 200);
        call(HttpMethod.POST, "/api/class/timetable", admin, Map.of("title", "Bad", "dayOfWeek", 9, "startTime", "09:00"), 400);
        assertEquals(1, call(HttpMethod.GET, "/api/class/timetable", ben, null, 200).size());
    }

    private HttpHeaders authOnly(String t) { HttpHeaders h = new HttpHeaders(); h.setBearerAuth(t); return h; }
}
