package com.urdms.server.share;

import com.urdms.server.security.UserPrincipal;
import com.urdms.server.service.AuditService;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.core.io.FileSystemResource;
import org.springframework.core.io.Resource;
import org.springframework.http.*;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.web.server.ResponseStatusException;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.time.Instant;
import java.util.*;

/** Notice board, assignments + hand-in, help requests, timetable and the shared class folder. */
@RestController
@RequestMapping("/api/class")
public class ClassController {
    private static final String TEACHER = "hasAnyRole('ADMIN','OPERATOR')";
    private final ShNoticeRepo notices;
    private final ShAssignmentRepo assignments;
    private final ShSubmissionRepo submissions;
    private final ShHelpRepo helps;
    private final ShTimetableRepo timetable;
    private final ShClassFileRepo classFiles;
    private final ShareHub hub;
    private final AuditService audit;
    private final ShareSettingsService settings;
    private final Path root;

    public ClassController(ShNoticeRepo notices, ShAssignmentRepo assignments, ShSubmissionRepo submissions, ShHelpRepo helps,
                           ShTimetableRepo timetable, ShClassFileRepo classFiles, ShareHub hub, AuditService audit,
                           ShareSettingsService settings, @Value("${urdms.share-dir:./data/share}") String dir) throws IOException {
        this.notices = notices; this.assignments = assignments; this.submissions = submissions; this.helps = helps;
        this.timetable = timetable; this.classFiles = classFiles; this.hub = hub; this.audit = audit; this.settings = settings;
        this.root = Path.of(dir).toAbsolutePath().normalize().resolve("class");
        Files.createDirectories(root.resolve("submissions"));
        Files.createDirectories(root.resolve("folder"));
    }

    private static ResponseStatusException bad(String m) { return new ResponseStatusException(HttpStatus.BAD_REQUEST, m); }
    private static String need(String s, String what, int max) {
        if (s == null || s.isBlank()) throw bad(what + " is required");
        s = s.trim();
        if (s.length() > max) throw bad(what + " is too long (max " + max + ")");
        return s;
    }

    // ------------------------------------------------------------------ notices

    public record NoticeReq(String title, String body, Boolean pinned) {}

    @GetMapping("/notices")
    public List<ShNotice> notices() { return notices.findAllByOrderByPinnedDescCreatedAtDesc(); }

    @PostMapping("/notices") @PreAuthorize(TEACHER)
    public ShNotice addNotice(@RequestBody NoticeReq r, @AuthenticationPrincipal UserPrincipal u) {
        ShNotice n = new ShNotice();
        n.title = need(r.title(), "Title", 120);
        n.body = r.body() == null ? "" : r.body().substring(0, Math.min(4000, r.body().length()));
        n.pinned = Boolean.TRUE.equals(r.pinned());
        n.author = u.username();
        notices.save(n);
        audit.log(u.username(), "NOTICE_POST", n.title, null);
        hub.toAll(Map.of("type", "notice_new", "notice", n));
        return n;
    }

    @PutMapping("/notices/{id}") @PreAuthorize(TEACHER)
    public ShNotice editNotice(@PathVariable long id, @RequestBody NoticeReq r) {
        ShNotice n = notices.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        if (r.title() != null) n.title = need(r.title(), "Title", 120);
        if (r.body() != null) n.body = r.body().substring(0, Math.min(4000, r.body().length()));
        if (r.pinned() != null) n.pinned = r.pinned();
        return notices.save(n);
    }

    @DeleteMapping("/notices/{id}") @PreAuthorize(TEACHER)
    public Map<String, Object> delNotice(@PathVariable long id) { notices.deleteById(id); return Map.of("ok", true); }

    // ------------------------------------------------------------------ assignments

    public record AssignmentReq(String title, String description, String dueAt) {}

    @GetMapping("/assignments")
    public List<Map<String, Object>> assignments(@AuthenticationPrincipal UserPrincipal u) {
        List<Map<String, Object>> out = new ArrayList<>();
        for (ShAssignment a : assignments.findAllByOrderByDueAtAsc()) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("id", a.id); m.put("title", a.title); m.put("description", a.description); m.put("author", a.author);
            m.put("dueAt", a.dueAt); m.put("createdAt", a.createdAt);
            m.put("submissionCount", submissions.findByAssignmentIdOrderBySubmittedAtDesc(a.id).size());
            submissions.findByAssignmentIdAndStudentIgnoreCase(a.id, u.username()).ifPresent(s -> m.put("mine", subView(s)));
            out.add(m);
        }
        return out;
    }

    @PostMapping("/assignments") @PreAuthorize(TEACHER)
    public ShAssignment addAssignment(@RequestBody AssignmentReq r, @AuthenticationPrincipal UserPrincipal u) {
        ShAssignment a = new ShAssignment();
        a.title = need(r.title(), "Title", 120);
        a.description = r.description() == null ? "" : r.description().substring(0, Math.min(4000, r.description().length()));
        try { a.dueAt = r.dueAt() == null || r.dueAt().isBlank() ? null : Instant.parse(r.dueAt()); } catch (Exception e) { throw bad("Deadline must be an ISO date-time"); }
        a.author = u.username();
        assignments.save(a);
        audit.log(u.username(), "ASSIGNMENT_CREATE", a.title, String.valueOf(a.dueAt));
        hub.toAll(Map.of("type", "assignment_new", "assignment", Map.of("id", a.id, "title", a.title)));
        return a;
    }

    @DeleteMapping("/assignments/{id}") @PreAuthorize(TEACHER)
    public Map<String, Object> delAssignment(@PathVariable long id, @AuthenticationPrincipal UserPrincipal u) {
        for (ShSubmission s : submissions.findByAssignmentIdOrderBySubmittedAtDesc(id)) { try { Files.deleteIfExists(Path.of(s.path)); } catch (Exception ignored) { } }
        submissions.deleteByAssignmentId(id);
        assignments.deleteById(id);
        audit.log(u.username(), "ASSIGNMENT_DELETE", String.valueOf(id), null);
        return Map.of("ok", true);
    }

    private Map<String, Object> subView(ShSubmission s) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("id", s.id); m.put("student", s.student); m.put("name", s.name); m.put("size", s.size); m.put("sha256", s.sha256);
        m.put("late", s.late); m.put("note", s.note); m.put("submittedAt", s.submittedAt); m.put("assignmentId", s.assignmentId);
        return m;
    }

    /** Student hands in (or replaces) a file. Late hand-ins are accepted but flagged. */
    @PostMapping("/assignments/{id}/submit")
    public Map<String, Object> submit(@PathVariable long id, @RequestPart("file") MultipartFile file,
                                      @RequestParam(value = "note", required = false) String note,
                                      @AuthenticationPrincipal UserPrincipal u) throws Exception {
        if (!settings.get().enabled) throw new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, "Sharing is switched off");
        ShAssignment a = assignments.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "Assignment not found"));
        if (file.isEmpty()) throw bad("The file is empty");
        long max = Math.min(settings.get().maxFileMb, 100) * 1024 * 1024;
        if (file.getSize() > max) throw new ResponseStatusException(HttpStatus.PAYLOAD_TOO_LARGE, "Hand-in files are limited to " + max / 1048576 + " MB");
        ShSubmission s = submissions.findByAssignmentIdAndStudentIgnoreCase(id, u.username()).orElseGet(ShSubmission::new);
        if (s.path != null) Files.deleteIfExists(Path.of(s.path));
        s.assignmentId = id;
        s.student = u.username();
        s.name = ShareRelayController.clean(file.getOriginalFilename());
        Path dest = root.resolve("submissions").resolve(UUID.randomUUID().toString());
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        try (InputStream in = new DigestInputStream(file.getInputStream(), md)) { Files.copy(in, dest); }
        s.path = dest.toString();
        s.size = file.getSize();
        s.sha256 = HexFormat.of().formatHex(md.digest());
        s.submittedAt = Instant.now();
        s.late = a.dueAt != null && s.submittedAt.isAfter(a.dueAt);
        s.note = note == null ? null : note.substring(0, Math.min(1000, note.length()));
        submissions.save(s);
        audit.log(u.username(), "ASSIGNMENT_SUBMIT", a.title, s.name + (s.late ? " (LATE)" : ""));
        hub.toStaff(Map.of("type", "submission_new", "assignmentId", id, "student", u.username(), "title", a.title, "late", s.late));
        return subView(s);
    }

    @GetMapping("/assignments/{id}/submissions") @PreAuthorize("hasRole('VIEWER')")
    public List<Map<String, Object>> subs(@PathVariable long id) {
        return submissions.findByAssignmentIdOrderBySubmittedAtDesc(id).stream().map(this::subView).toList();
    }

    @GetMapping("/submissions/{id}/download")
    public ResponseEntity<Resource> subDownload(@PathVariable long id, @AuthenticationPrincipal UserPrincipal u) {
        ShSubmission s = submissions.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        if (!u.isStaff() && !s.student.equalsIgnoreCase(u.username())) throw new ResponseStatusException(HttpStatus.FORBIDDEN);
        return file(Path.of(s.path), s.name);
    }

    private ResponseEntity<Resource> file(Path p, String name) {
        if (!Files.exists(p)) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "File is gone");
        return ResponseEntity.ok().contentType(MediaType.APPLICATION_OCTET_STREAM)
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.attachment().filename(name, StandardCharsets.UTF_8).build().toString())
                .header("X-Content-Type-Options", "nosniff")
                .body(new FileSystemResource(p));
    }

    // ------------------------------------------------------------------ help requests

    public record HelpReq(String message, String place) {}
    public record HelpUpdate(String status, String reply) {}

    @PostMapping("/help")
    public ShHelp askHelp(@RequestBody HelpReq r, @AuthenticationPrincipal UserPrincipal u) {
        if (helps.countByStudentIgnoreCaseAndStatus(u.username(), "OPEN") >= 3)
            throw new ResponseStatusException(HttpStatus.TOO_MANY_REQUESTS, "You already have 3 open requests. Wait for the teacher.");
        ShHelp h = new ShHelp();
        h.student = u.username();
        h.message = need(r.message(), "Message", 500);
        h.place = r.place() == null ? null : r.place().substring(0, Math.min(80, r.place().length()));
        helps.save(h);
        hub.toStaff(Map.of("type", "help_new", "help", h));
        return h;
    }

    @GetMapping("/help")
    public List<ShHelp> listHelp(@AuthenticationPrincipal UserPrincipal u) {
        return u.isStaff() ? helps.findAllByOrderByCreatedAtDesc() : helps.findByStudentIgnoreCaseOrderByCreatedAtDesc(u.username());
    }

    @PutMapping("/help/{id}") @PreAuthorize(TEACHER)
    public ShHelp updateHelp(@PathVariable long id, @RequestBody HelpUpdate r, @AuthenticationPrincipal UserPrincipal u) {
        ShHelp h = helps.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        if (r.status() != null) h.status = "DONE".equalsIgnoreCase(r.status()) ? "DONE" : "OPEN";
        if (r.reply() != null) h.reply = r.reply().substring(0, Math.min(1000, r.reply().length()));
        h.handledBy = u.username();
        helps.save(h);
        hub.toUser(h.student, Map.of("type", "help_update", "help", h));
        return h;
    }

    // ------------------------------------------------------------------ timetable

    @GetMapping("/timetable")
    public List<ShTimetable> timetable() { return timetable.findAll(); }

    @PostMapping("/timetable") @PreAuthorize(TEACHER)
    public ShTimetable addTt(@RequestBody ShTimetable t) { return timetable.save(validTt(t, new ShTimetable())); }

    @PutMapping("/timetable/{id}") @PreAuthorize(TEACHER)
    public ShTimetable editTt(@PathVariable long id, @RequestBody ShTimetable t) {
        return timetable.save(validTt(t, timetable.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND))));
    }

    @DeleteMapping("/timetable/{id}") @PreAuthorize(TEACHER)
    public Map<String, Object> delTt(@PathVariable long id) { timetable.deleteById(id); return Map.of("ok", true); }

    private ShTimetable validTt(ShTimetable in, ShTimetable out) {
        out.title = need(in.title, "Title", 120);
        out.kind = "EXAM".equalsIgnoreCase(in.kind) ? "EXAM" : "CLASS";
        if (in.startTime == null || !in.startTime.matches("\\d\\d:\\d\\d")) throw bad("Start time must be HH:mm");
        if (in.endTime != null && !in.endTime.isBlank() && !in.endTime.matches("\\d\\d:\\d\\d")) throw bad("End time must be HH:mm");
        out.startTime = in.startTime; out.endTime = in.endTime == null || in.endTime.isBlank() ? null : in.endTime;
        if (in.date != null && !in.date.isBlank()) {
            if (!in.date.matches("\\d{4}-\\d\\d-\\d\\d")) throw bad("Date must be yyyy-MM-dd");
            out.date = in.date; out.dayOfWeek = null;
        } else {
            if (in.dayOfWeek == null || in.dayOfWeek < 1 || in.dayOfWeek > 7) throw bad("Pick a weekday or a date");
            out.dayOfWeek = in.dayOfWeek; out.date = null;
        }
        out.room = in.room; out.notes = in.notes == null ? null : in.notes.substring(0, Math.min(500, in.notes.length()));
        return out;
    }

    // ------------------------------------------------------------------ shared class folder

    @GetMapping("/files")
    public List<ShClassFile> files() { return classFiles.findAllByOrderByCreatedAtDesc(); }

    @PostMapping("/files") @PreAuthorize(TEACHER)
    public ShClassFile addFile(@RequestPart("file") MultipartFile file, @AuthenticationPrincipal UserPrincipal u) throws IOException {
        if (file.isEmpty()) throw bad("The file is empty");
        ShClassFile f = new ShClassFile();
        f.name = ShareRelayController.clean(file.getOriginalFilename());
        f.size = file.getSize();
        f.uploader = u.username();
        Path dest = root.resolve("folder").resolve(UUID.randomUUID().toString());
        try (InputStream in = file.getInputStream()) { Files.copy(in, dest); }
        f.path = dest.toString();
        classFiles.save(f);
        audit.log(u.username(), "CLASSFILE_ADD", f.name, f.size + " bytes");
        hub.toAll(Map.of("type", "classfile_new", "name", f.name));
        return f;
    }

    @GetMapping("/files/{id}/download")
    public ResponseEntity<Resource> fileDownload(@PathVariable long id) {
        ShClassFile f = classFiles.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        return file(Path.of(f.path), f.name);
    }

    @DeleteMapping("/files/{id}") @PreAuthorize(TEACHER)
    public Map<String, Object> delFile(@PathVariable long id) throws IOException {
        classFiles.findById(id).ifPresent(f -> { try { Files.deleteIfExists(Path.of(f.path)); } catch (IOException ignored) { } classFiles.delete(f); });
        return Map.of("ok", true);
    }
}
