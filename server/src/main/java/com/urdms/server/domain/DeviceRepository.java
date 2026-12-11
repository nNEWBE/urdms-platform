package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;

import java.util.List;

public interface DeviceRepository extends JpaRepository<Device, Long> {
    java.util.Optional<Device> findByTokenHash(String tokenHash);
    List<Device> findByOwnerUsernameIgnoreCase(String ownerUsername);
    List<Device> findByLab(String lab);
}
