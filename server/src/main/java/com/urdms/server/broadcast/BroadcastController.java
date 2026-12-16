package com.urdms.server.broadcast;

import com.urdms.server.domain.LabRepository;
import com.urdms.server.domain.Role;
import com.urdms.server.security.Current;
import org.springframework.http.HttpStatus;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.util.LinkedHashMap;
import java.util.Map;

/** Admin screen broadcast to lab PCs: start, stop and status. The frames themselves go over /ws/broadcast. */
@RestController
@RequestMapping("/api/broadcast")
public class BroadcastController {
    public record StartReq(Long labId, Boolean lock) {}

    private final ScreenBroadcast broadcast;
    private final LabRepository labs;

    public BroadcastController(ScreenBroadcast broadcast, LabRepository labs) { this.broadcast = broadcast; this.labs = labs; }

    /** Anyone signed in may see whether a broadcast is on (consoles offer to watch it); admins get per-viewer detail. */
    @GetMapping
    public Map<String, Object> status() {
        var me = Current.user();
        return broadcast.status(me != null && me.atLeast(Role.ADMIN));
    }

    /** Returns the broadcast id and the one-time key the sharing console uses to upload frames. */
    @PostMapping("/start")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> start(@RequestBody(required = false) StartReq r) {
        String lab = null;
        if (r != null && r.labId() != null) {
            lab = labs.findById(r.labId()).map(l -> l.name)
                    .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "No such lab"));
        }
        boolean lock = r == null || r.lock() == null || r.lock();
        try {
            ScreenBroadcast.State s = broadcast.start(Current.name(), lab, lock);
            Map<String, Object> m = new LinkedHashMap<>(broadcast.status(false));
            m.put("key", s.key());
            m.put("path", "/ws/broadcast");
            return m;
        } catch (IllegalStateException e) {
            throw new ResponseStatusException(HttpStatus.CONFLICT, e.getMessage());
        }
    }

    @PostMapping("/stop")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> stop() {
        broadcast.stop(Current.name(), null);
        return broadcast.status(false);
    }
}
