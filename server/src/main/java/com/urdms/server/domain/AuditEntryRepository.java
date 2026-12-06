package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;

public interface AuditEntryRepository extends JpaRepository<AuditEntry, Long> {
    java.util.List<AuditEntry> findTop500ByOrderByIdDesc();
}
