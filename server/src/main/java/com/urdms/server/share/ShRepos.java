package com.urdms.server.share;

import org.springframework.data.jpa.repository.JpaRepository;
import java.time.Instant;
import java.util.List;
import java.util.Optional;

interface ShRelayRepo extends JpaRepository<ShRelay, String> {
    Optional<ShRelay> findByLinkToken(String t);
    List<ShRelay> findByToUserIgnoreCaseAndStatusOrderByCreatedAtDesc(String u, String s);
    List<ShRelay> findByOwnerIgnoreCaseAndStatusNotOrderByCreatedAtDesc(String u, String s);
    List<ShRelay> findByStatusNot(String s);
    List<ShRelay> findByExpiresAtBeforeAndStatusNot(Instant t, String s);
    List<ShRelay> findByStatusAndCreatedAtBefore(String s, Instant t);
}
interface ShLogRepo extends JpaRepository<ShLog, Long> {
    List<ShLog> findTop300ByOrderByAtDesc();
}
interface ShNoticeRepo extends JpaRepository<ShNotice, Long> {
    List<ShNotice> findAllByOrderByPinnedDescCreatedAtDesc();
}
interface ShAssignmentRepo extends JpaRepository<ShAssignment, Long> {
    List<ShAssignment> findAllByOrderByDueAtAsc();
}
interface ShSubmissionRepo extends JpaRepository<ShSubmission, Long> {
    List<ShSubmission> findByAssignmentIdOrderBySubmittedAtDesc(Long a);
    Optional<ShSubmission> findByAssignmentIdAndStudentIgnoreCase(Long a, String s);
    List<ShSubmission> findByStudentIgnoreCase(String s);
    void deleteByAssignmentId(Long a);
}
interface ShHelpRepo extends JpaRepository<ShHelp, Long> {
    List<ShHelp> findAllByOrderByCreatedAtDesc();
    List<ShHelp> findByStudentIgnoreCaseOrderByCreatedAtDesc(String s);
    long countByStudentIgnoreCaseAndStatus(String s, String st);
}
interface ShTimetableRepo extends JpaRepository<ShTimetable, Long> {}
interface ShClassFileRepo extends JpaRepository<ShClassFile, Long> {
    List<ShClassFile> findAllByOrderByCreatedAtDesc();
}
