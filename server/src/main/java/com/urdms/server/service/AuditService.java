package com.urdms.server.service;

import com.urdms.server.domain.AuditEntry;
import com.urdms.server.domain.AuditEntryRepository;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Service;

@Service
public class AuditService {
    private static final Logger log = LoggerFactory.getLogger("AUDIT");
    private final AuditEntryRepository repo;

    public AuditService(AuditEntryRepository repo) { this.repo = repo; }

    public void log(String actor, String action, String target, String details) {
        AuditEntry e = new AuditEntry();
        e.actor = actor;
        e.action = action;
        e.target = target;
        e.details = details == null ? null : (details.length() > 1990 ? details.substring(0, 1990) : details);
        repo.save(e);
        log.info("{} {} {} {}", actor, action, target, details == null ? "" : details);
    }
}
