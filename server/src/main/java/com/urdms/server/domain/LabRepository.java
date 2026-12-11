package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;

public interface LabRepository extends JpaRepository<Lab, Long> {
    java.util.Optional<Lab> findByNameIgnoreCase(String name);
}
