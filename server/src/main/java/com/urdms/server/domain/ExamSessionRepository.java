package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;
import java.util.List;

public interface ExamSessionRepository extends JpaRepository<ExamSession, String> {
    List<ExamSession> findByStatus(String status);
    List<ExamSession> findTop20ByOrderByStartedAtDesc();
}
