package com.urdms.agent;

import dev.onvoid.webrtc.RTCStats;
import dev.onvoid.webrtc.RTCStatsReport;
import dev.onvoid.webrtc.RTCStatsType;

import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;

/**
 * Reads the numbers that say why a stream is slow, from two consecutive getStats() reports of the
 * sending side. The deciding field is {@code qualityLimitationReason}: "cpu" means the encoder or
 * capture cannot keep up, "bandwidth" means the network, "none" means the sender is fine and any
 * remaining lag is on the viewer or the network path.
 */
final class StreamStats {
    /** Cumulative counters from one report. */
    record Snapshot(long timestampUs, double captured, double encoded, double sent, double encodeSec,
                    double bytes, int width, int height, String encoder, String limit, String codec, double rttSec) {}

    private StreamStats() {}

    static Snapshot sender(RTCStatsReport report) {
        double captured = 0, encoded = 0, sent = 0, encodeSec = 0, bytes = 0, rtt = -1;
        int w = 0, h = 0;
        String encoder = "?", limit = "?", codecId = null;
        Map<String, RTCStats> all = report.getStats();
        for (RTCStats s : all.values()) {
            Map<String, Object> a = s.getAttributes();
            if (!"video".equals(String.valueOf(a.get("kind")))) continue;
            if (s.getType() == RTCStatsType.OUTBOUND_RTP) {
                encoded += num(a.get("framesEncoded"));
                sent += num(a.get("framesSent"));
                encodeSec += num(a.get("totalEncodeTime"));
                bytes += num(a.get("bytesSent"));
                w = Math.max(w, (int) num(a.get("frameWidth")));
                h = Math.max(h, (int) num(a.get("frameHeight")));
                if (a.get("encoderImplementation") != null) encoder = String.valueOf(a.get("encoderImplementation"));
                if (a.get("qualityLimitationReason") != null) limit = String.valueOf(a.get("qualityLimitationReason"));
                if (a.get("codecId") != null) codecId = String.valueOf(a.get("codecId"));
            } else if (s.getType() == RTCStatsType.MEDIA_SOURCE) {
                captured += num(a.get("frames"));
            } else if (s.getType() == RTCStatsType.REMOTE_INBOUND_RTP && a.get("roundTripTime") != null) {
                rtt = num(a.get("roundTripTime"));
            }
        }
        String codec = "?";
        if (codecId != null && all.get(codecId) != null) {
            codec = VideoTuning.shortCodec(String.valueOf(all.get(codecId).getAttributes().get("mimeType")));
        }
        return new Snapshot(report.getTimestamp(), captured, encoded, sent, encodeSec, bytes, w, h, encoder, limit, codec, rtt);
    }

    /**
     * Whether the connection in use goes through a TURN relay: true / false, or null while no
     * candidate pair has been selected yet. Reads the transport's selected pair; falls back to a
     * nominated, succeeded pair for builds that do not report {@code selectedCandidatePairId}.
     */
    static Boolean relayed(RTCStatsReport report) {
        Map<String, RTCStats> all = report.getStats();
        RTCStats pair = null;
        for (RTCStats s : all.values()) {
            if (s.getType() == RTCStatsType.TRANSPORT) {
                Object id = s.getAttributes().get("selectedCandidatePairId");
                if (id != null && all.get(String.valueOf(id)) != null) { pair = all.get(String.valueOf(id)); break; }
            }
        }
        if (pair == null) {
            for (RTCStats s : all.values()) {
                Map<String, Object> a = s.getAttributes();
                if (s.getType() == RTCStatsType.CANDIDATE_PAIR && Boolean.TRUE.equals(a.get("nominated"))
                        && "succeeded".equalsIgnoreCase(String.valueOf(a.get("state")))) { pair = s; break; }
            }
        }
        if (pair == null) return null;
        return isRelay(all.get(String.valueOf(pair.getAttributes().get("localCandidateId"))))
                || isRelay(all.get(String.valueOf(pair.getAttributes().get("remoteCandidateId"))));
    }

    private static boolean isRelay(RTCStats candidate) {
        return candidate != null && "relay".equalsIgnoreCase(String.valueOf(candidate.getAttributes().get("candidateType")));
    }

    /** One line, and the same values as a map for the viewer's overlay. */
    static Map<String, Object> delta(Snapshot prev, Snapshot now) {
        double sec = Math.max(0.001, (now.timestampUs() - prev.timestampUs()) / 1_000_000.0);
        double frames = now.encoded() - prev.encoded();
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("res", now.width() + "x" + now.height());
        m.put("codec", now.codec());
        m.put("encoder", now.encoder());
        m.put("captureFps", round((now.captured() - prev.captured()) / sec));
        m.put("sendFps", round((now.sent() - prev.sent()) / sec));
        m.put("encodeMs", frames > 0 ? round((now.encodeSec() - prev.encodeSec()) * 1000 / frames) : 0);
        m.put("kbps", Math.round((now.bytes() - prev.bytes()) * 8 / 1000 / sec));
        m.put("limit", now.limit());
        if (now.rttSec() >= 0) m.put("rttMs", Math.round(now.rttSec() * 1000));
        return m;
    }

    static String line(Map<String, Object> d) {
        return String.format(Locale.ROOT, "%s %s [%s] capture %s fps, sent %s fps, encode %s ms/frame, %s kbps, limited by %s%s",
                d.get("res"), d.get("codec"), d.get("encoder"), d.get("captureFps"), d.get("sendFps"), d.get("encodeMs"),
                d.get("kbps"), d.get("limit"), d.containsKey("rttMs") ? ", rtt " + d.get("rttMs") + " ms" : "");
    }

    static double num(Object v) {
        if (v instanceof Number n) return n.doubleValue();
        if (v == null) return 0;
        try { return Double.parseDouble(v.toString()); } catch (NumberFormatException e) { return 0; }
    }

    private static double round(double v) { return Math.round(v * 10) / 10.0; }
}
