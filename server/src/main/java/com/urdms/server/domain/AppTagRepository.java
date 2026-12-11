package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;
import java.util.Optional;

public interface AppTagRepository extends JpaRepository<AppTag, Long> {
    Optional<AppTag> findByAppName(String appName);
}
