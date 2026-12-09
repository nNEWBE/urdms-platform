package com.urdms.server.domain;

import org.springframework.data.domain.Pageable;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.transaction.annotation.Transactional;

import java.time.Instant;
import java.util.List;

public interface DeviceActivityLogRepository extends JpaRepository<DeviceActivityLog, Long> {
    List<DeviceActivityLog> findByDeviceIdOrderByTimestampDesc(long deviceId, Pageable pageable);
    List<DeviceActivityLog> findByDeviceIdAndCategoryOrderByTimestampDesc(long deviceId, String category, Pageable pageable);

    @Transactional
    long deleteByDeviceId(long deviceId);

    @Transactional
    long deleteByTimestampBefore(Instant cutoff);
}

