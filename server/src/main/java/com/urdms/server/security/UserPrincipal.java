package com.urdms.server.security;

import com.urdms.server.domain.Role;

public record UserPrincipal(String username, Role role) {
    /** Staff hierarchy: SUPER_ADMIN > ADMIN > OPERATOR > VIEWER. A USER (client) is not staff and is below all of them. */
    public boolean atLeast(Role r) {
        return switch (r) {
            case USER -> true;
            case VIEWER -> role != Role.USER;
            case OPERATOR -> role == Role.OPERATOR || role == Role.ADMIN || role == Role.SUPER_ADMIN;
            case ADMIN -> role == Role.ADMIN || role == Role.SUPER_ADMIN;
            case SUPER_ADMIN -> role == Role.SUPER_ADMIN;
        };
    }

    /** True for SUPER_ADMIN, ADMIN, OPERATOR and VIEWER: everyone who may see every PC. */
    public boolean isStaff() { return role != Role.USER; }

    /** Whether this account may see (and open a screen session to) a PC owned by {@code owner}. */
    public boolean canSee(String owner) {
        return isStaff() || (owner != null && owner.equalsIgnoreCase(username));
    }
}
