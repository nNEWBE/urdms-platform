package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;

public interface CommandRecordRepository extends JpaRepository<CommandRecord, String> {
    java.util.List<CommandRecord> findTop50ByDeviceIdOrderByCreatedAtDesc(Long deviceId);
}
