package com.urdms.server.domain;

/**
 * ADMIN: everything. OPERATOR: view + control all PCs and run safe commands.
 * VIEWER: sees every PC (watch only, no control). USER: a client who sees and connects to only the PCs assigned to them.
 */
public enum Role { ADMIN, OPERATOR, VIEWER, USER }
