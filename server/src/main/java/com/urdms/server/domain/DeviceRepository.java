package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;

public interface DeviceRepository extends JpaRepository<Device, Long> {
    java.util.Optional<Device> findByTokenHash(String tokenHash);
}
