package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;
import java.time.Instant;
import java.util.List;

public interface MetricSampleRepository extends JpaRepository<MetricSample, Long> {
    List<MetricSample> findByAtAfterOrderByAtAsc(Instant after);
    void deleteByAtBefore(Instant before);
}
