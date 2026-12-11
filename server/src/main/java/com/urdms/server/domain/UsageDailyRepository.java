package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;
import java.time.LocalDate;
import java.util.List;
import java.util.Optional;

public interface UsageDailyRepository extends JpaRepository<UsageDaily, Long> {
    Optional<UsageDaily> findByDayAndMetricAndLabAndName(LocalDate day, String metric, String lab, String name);
    List<UsageDaily> findByDayGreaterThanEqual(LocalDate from);
    void deleteByDayBefore(LocalDate before);
}
