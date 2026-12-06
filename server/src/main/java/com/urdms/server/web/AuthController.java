package com.urdms.server.web;

import com.urdms.server.domain.UserAccount;
import com.urdms.server.domain.UserAccountRepository;
import com.urdms.server.security.Current;
import com.urdms.server.security.JwtService;
import com.urdms.server.security.UserPrincipal;
import com.urdms.server.service.AuditService;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import org.springframework.http.HttpStatus;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.time.Instant;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

@RestController
@RequestMapping("/api")
@Validated
public class AuthController {
    record LoginReq(@NotBlank String username, @NotBlank String password) {}
    record ChangePasswordReq(@NotBlank String oldPassword, @NotBlank @Size(min = 8, max = 128) String newPassword) {}

    private final UserAccountRepository users;
    private final PasswordEncoder encoder;
    private final JwtService jwt;
    private final AuditService audit;
    /** Simple brute-force protection: failed attempts per IP within a 10-minute window. */
    private final Map<String, long[]> failures = new ConcurrentHashMap<>();

    public AuthController(UserAccountRepository users, PasswordEncoder encoder, JwtService jwt, AuditService audit) {
        this.users = users; this.encoder = encoder; this.jwt = jwt; this.audit = audit;
    }

    @GetMapping("/health")
    public Map<String, Object> health() {
        return Map.of("status", "ok", "service", "urdms-server", "time", Instant.now().toString());
    }

    @PostMapping("/auth/login")
    public Map<String, Object> login(@RequestBody @Validated LoginReq req, HttpServletRequest http) {
        String ip = http.getRemoteAddr();
        RateLimit.check(failures, ip, 10, "Too many failed logins. Try again in 10 minutes.");
        UserAccount u = users.findByUsername(req.username().trim()).orElse(null);
        if (u == null || !encoder.matches(req.password(), u.passwordHash)) {
            RateLimit.fail(failures, ip);
            audit.log(req.username(), "LOGIN_FAILED", "server", "from " + ip);
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Invalid username or password");
        }
        failures.remove(ip);
        audit.log(u.username, "LOGIN", "server", "from " + ip);
        return Map.of("token", jwt.issue(u.username, u.role), "username", u.username, "role", u.role.name());
    }

    @GetMapping("/me")
    public UserPrincipal me() { return Current.user(); }

    @PostMapping("/me/password")
    public Map<String, String> changePassword(@RequestBody @Validated ChangePasswordReq req) {
        UserAccount u = users.findByUsername(Current.name()).orElseThrow();
        if (!encoder.matches(req.oldPassword(), u.passwordHash))
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Current password is wrong");
        u.passwordHash = encoder.encode(req.newPassword());
        users.save(u);
        audit.log(u.username, "PASSWORD_CHANGED", "server", null);
        return Map.of("status", "ok");
    }
}
