package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;

public interface SoftwareRequestRepository extends JpaRepository<SoftwareRequest, Long> {
    java.util.List<SoftwareRequest> findAllByOrderByIdDesc();
    java.util.List<SoftwareRequest> findByDeviceIdOrderByIdDesc(Long deviceId);
}
