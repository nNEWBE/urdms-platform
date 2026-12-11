package com.urdms.server.service;

import org.springframework.stereotype.Service;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Remembers agents that tried to connect with a token the server does not know (a PC that was deleted from the
 * console, or paired against another server). Such a PC can never go online or receive an update until it is
 * paired again, so the Updates page lists them instead of leaving the admin to wonder why a PC never appears.
 * Only a short fingerprint of the token is kept, never the token.
 */
@Service
public class RejectedAgents {
    public record Entry(String fingerprint, String ip, long attempts, Instant firstAt, Instant lastAt) {}

    private static final class Slot { String ip; long n; Instant first = Instant.now(), last = Instant.now(); }

    private final Map<String, Slot> seen = new ConcurrentHashMap<>();

    public void record(String token, String ip) {
        String fp = token == null ? "(none)" : Tokens.sha256(token).substring(0, 8);
        if (seen.size() > 500 && !seen.containsKey(fp)) return;
        Slot s = seen.computeIfAbsent(fp, k -> new Slot());
        synchronized (s) {
            s.ip = ip;
            s.n++;
            s.last = Instant.now();
        }
    }

    /** Agents that tried within the last {@code minutes}, newest first. */
    public List<Entry> recent(int minutes) {
        Instant cutoff = Instant.now().minusSeconds(minutes * 60L);
        List<Entry> out = new ArrayList<>();
        seen.forEach((fp, s) -> {
            synchronized (s) {
                if (s.last.isAfter(cutoff)) out.add(new Entry(fp, s.ip, s.n, s.first, s.last));
            }
        });
        out.sort(Comparator.comparing(Entry::lastAt).reversed());
        return out;
    }
}
