package com.urdms.server.web;

import org.springframework.http.HttpStatus;
import org.springframework.web.server.ResponseStatusException;

import java.util.Map;

/** Tiny fixed-window failure counter: entry = {windowStartMillis, failures}. */
final class RateLimit {
    private static final long WINDOW_MS = 10 * 60 * 1000;

    private RateLimit() {}

    static void check(Map<String, long[]> map, String key, int max, String message) {
        long[] e = map.get(key);
        if (e == null) return;
        if (System.currentTimeMillis() - e[0] > WINDOW_MS) { map.remove(key); return; }
        if (e[1] >= max) throw new ResponseStatusException(HttpStatus.TOO_MANY_REQUESTS, message);
    }

    static void fail(Map<String, long[]> map, String key) {
        map.compute(key, (k, e) -> {
            long now = System.currentTimeMillis();
            if (e == null || now - e[0] > WINDOW_MS) return new long[]{now, 1};
            e[1]++;
            return e;
        });
    }
}
