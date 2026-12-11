package com.urdms.server.domain;

import org.springframework.data.jpa.repository.JpaRepository;
import java.util.List;

public interface ExamViolationRepository extends JpaRepository<ExamViolation, Long> {
    List<ExamViolation> findTop300ByOrderByIdDesc();
    List<ExamViolation> findTop300ByExamIdOrderByIdDesc(String examId);
}
