package com.urdms.server.domain;

/**
 * SUPER_ADMIN: everything ADMIN can do, plus managing ADMIN and SUPER_ADMIN accounts.
 * ADMIN: everything else. OPERATOR: view + control all PCs and run safe commands.
 * VIEWER: sees every PC (watch only, no control). USER: a client who sees and connects to only the PCs assigned to them.
 */
public enum Role { SUPER_ADMIN, ADMIN, OPERATOR, VIEWER, USER;

    /** Admin-level accounts (ADMIN and SUPER_ADMIN): only a super admin may create, change or delete them. */
    public boolean isAdminLevel() { return this == ADMIN || this == SUPER_ADMIN; }
}
