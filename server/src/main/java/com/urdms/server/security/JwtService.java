package com.urdms.server.security;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.domain.Role;
import com.urdms.server.domain.UserAccountRepository;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.Instant;
import java.util.Base64;
import java.util.Map;

/** Minimal HS256 JWT implementation (no external dependency). */
@Service
public class JwtService {
    private static final Base64.Encoder ENC = Base64.getUrlEncoder().withoutPadding();
    private static final Base64.Decoder DEC = Base64.getUrlDecoder();
    private final byte[] secret;
    private final long ttlSeconds;
    private final ObjectMapper json = new ObjectMapper();
    private final UserAccountRepository users;

    public JwtService(@Value("${urdms.jwt-secret}") String secret, @Value("${urdms.jwt-hours:12}") long hours,
                      UserAccountRepository users) {
        this.users = users;
        if (secret.length() < 32) throw new IllegalStateException("urdms.jwt-secret must be at least 32 characters");
        this.secret = secret.getBytes(StandardCharsets.UTF_8);
        this.ttlSeconds = hours * 3600;
    }

    public String issue(String username, Role role) {
        try {
            String header = ENC.encodeToString("{\"alg\":\"HS256\",\"typ\":\"JWT\"}".getBytes(StandardCharsets.UTF_8));
            long now = Instant.now().getEpochSecond();
            String payload = ENC.encodeToString(json.writeValueAsBytes(Map.of(
                    "sub", username, "role", role.name(), "iat", now, "exp", now + ttlSeconds)));
            return header + "." + payload + "." + sign(header + "." + payload);
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    /** @return the authenticated principal, or null if the token is invalid or expired. */
    public UserPrincipal verify(String token) {
        try {
            if (token == null) return null;
            String[] p = token.split("\\.");
            if (p.length != 3) return null;
            byte[] expected = sign(p[0] + "." + p[1]).getBytes(StandardCharsets.US_ASCII);
            if (!MessageDigest.isEqual(expected, p[2].getBytes(StandardCharsets.US_ASCII))) return null;
            Map<?, ?> claims = json.readValue(DEC.decode(p[1]), Map.class);
            long exp = ((Number) claims.get("exp")).longValue();
            if (Instant.now().getEpochSecond() > exp) return null;
            // The role comes from the database, not the token, so a role change or a deleted account takes
            // effect on the very next request instead of when the token expires.
            return users.findByUsername((String) claims.get("sub"))
                    .map(u -> new UserPrincipal(u.username, u.role == null ? Role.VIEWER : u.role))
                    .orElse(null);
        } catch (Exception e) {
            return null;
        }
    }

    private String sign(String data) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(secret, "HmacSHA256"));
        return ENC.encodeToString(mac.doFinal(data.getBytes(StandardCharsets.US_ASCII)));
    }
}
