package com.urdms.server.security;

import com.urdms.server.domain.Role;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.authority.SimpleGrantedAuthority;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;
import java.util.ArrayList;
import java.util.List;

@Component
public class JwtFilter extends OncePerRequestFilter {
    private final JwtService jwt;

    public JwtFilter(JwtService jwt) { this.jwt = jwt; }

    @Override
    protected void doFilterInternal(HttpServletRequest req, HttpServletResponse res, FilterChain chain)
            throws ServletException, IOException {
        String h = req.getHeader("Authorization");
        if (h != null && h.startsWith("Bearer ")) {
            UserPrincipal p = jwt.verify(h.substring(7));
            if (p != null) {
                List<SimpleGrantedAuthority> auth = new ArrayList<>();
                if (p.role() == Role.USER) auth.add(new SimpleGrantedAuthority("ROLE_USER"));
                if (p.atLeast(Role.VIEWER)) auth.add(new SimpleGrantedAuthority("ROLE_VIEWER"));
                if (p.atLeast(Role.OPERATOR)) auth.add(new SimpleGrantedAuthority("ROLE_OPERATOR"));
                if (p.atLeast(Role.ADMIN)) auth.add(new SimpleGrantedAuthority("ROLE_ADMIN"));
                if (p.atLeast(Role.SUPER_ADMIN)) auth.add(new SimpleGrantedAuthority("ROLE_SUPER_ADMIN"));
                SecurityContextHolder.getContext().setAuthentication(new UsernamePasswordAuthenticationToken(p, null, auth));
            }
        }
        chain.doFilter(req, res);
    }
}
