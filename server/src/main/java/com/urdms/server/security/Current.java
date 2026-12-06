package com.urdms.server.security;

import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;

public final class Current {
    private Current() {}

    public static UserPrincipal user() {
        Authentication a = SecurityContextHolder.getContext().getAuthentication();
        return a != null && a.getPrincipal() instanceof UserPrincipal p ? p : null;
    }

    public static String name() {
        UserPrincipal p = user();
        return p == null ? "anonymous" : p.username();
    }
}
