package com.urdms.server.security;

import com.urdms.server.domain.Role;

public record UserPrincipal(String username, Role role) {
    /** Role hierarchy: ADMIN > OPERATOR > VIEWER. */
    public boolean atLeast(Role r) {
        return switch (r) {
            case VIEWER -> true;
            case OPERATOR -> role == Role.OPERATOR || role == Role.ADMIN;
            case ADMIN -> role == Role.ADMIN;
        };
    }
}
