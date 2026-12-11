package com.urdms.server.service;

import com.urdms.server.domain.*;
import com.urdms.server.ws.Hub;
import com.urdms.server.ws.LiveState;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Collects usage history for the analytics dashboard: how long each lab's PCs were online, which apps were in the
 * foreground, how many remote sessions and alerts there were, and a minute-by-minute fleet snapshot.
 * Counters accumulate in memory and are flushed to the database once a minute.
 */
@Service
public class AnalyticsService {
    private static final Logger log = LoggerFactory.getLogger(AnalyticsService.class);
    private static final String NO_LAB = "Unassigned";
    private static final ZoneId ZONE = ZoneId.systemDefault();

    private final Hub hub;
    private final DeviceRepository devices;
    private final MetricSampleRepository samples;
    private final UsageDailyRepository usage;
    private final CommandRecordRepository commandRepo;
    private final SoftwareRequestRepository requestRepo;
    private final Map<String, Long> pending = new ConcurrentHashMap<>();

    public AnalyticsService(Hub hub, DeviceRepository devices, MetricSampleRepository samples, UsageDailyRepository usage,
                            CommandRecordRepository commandRepo, SoftwareRequestRepository requestRepo) {
        this.hub = hub; this.devices = devices; this.samples = samples; this.usage = usage;
        this.commandRepo = commandRepo; this.requestRepo = requestRepo;
    }

    private static String lab(String l) { return l == null || l.isBlank() ? NO_LAB : l; }

    private void add(String metric, String lab, String name, long n) {
        pending.merge(metric + "\u0001" + lab(lab) + "\u0001" + name, n, Long::sum);
    }

    public void alert(String lab) { add("alert", lab, "", 1); }

    public void session(String lab, String mode) { add("session", lab, mode, 1); }

    /** Every 10 s: credit online time and foreground apps. */
    @Scheduled(fixedRate = 10_000, initialDelay = 10_000)
    public void tick() {
        for (Long id : hub.onlineIds()) {
            LiveState l = hub.live(id);
            String lab = lab(l.lab);
            add("online", lab, "", 10);
            String app = l.foregroundApp;
            if (app != null && !app.isBlank()) add("app", lab, app.trim().replaceAll("(?i)\\.exe$", ""), 10);
        }
    }

    /** Every minute: persist counters and take a fleet snapshot. */
    @Scheduled(fixedRate = 60_000, initialDelay = 60_000)
    public void flush() {
        drain();
        try {
            LocalDate today = LocalDate.now(ZONE);
            MetricSample s = new MetricSample();
            Set<Long> online = hub.onlineIds();
            s.total = (int) devices.count();
            s.online = online.size();
            double cpu = 0; int cn = 0, sessions = 0, alerts = 0;
            for (Long id : online) {
                LiveState l = hub.live(id);
                if (l.cpu != null) { cpu += l.cpu; cn++; }
                sessions += l.activeSessions;
                if (l.alert != null) alerts++;
            }
            s.avgCpu = cn == 0 ? 0 : Math.round(cpu / cn * 10) / 10.0;
            s.sessions = sessions;
            s.alerts = alerts;
            samples.save(s);
            if (Math.random() < 0.02) { // now and then
                samples.deleteByAtBefore(Instant.now().minus(Duration.ofDays(14)));
                usage.deleteByDayBefore(today.minusDays(120));
            }
        } catch (Exception e) {
            log.warn("Analytics flush failed: {}", e.toString());
        }
    }

    /** Writes the in-memory counters to the database. */
    private synchronized void drain() {
        try {
            LocalDate today = LocalDate.now(ZONE);
            for (String key : new ArrayList<>(pending.keySet())) {
                Long n = pending.remove(key);
                if (n == null || n == 0) continue;
                String[] p = key.split("\u0001", -1);
                UsageDaily u = usage.findByDayAndMetricAndLabAndName(today, p[0], p[1], p[2]).orElseGet(() -> {
                    UsageDaily x = new UsageDaily();
                    x.day = today; x.metric = p[0]; x.lab = p[1]; x.name = p[2];
                    return x;
                });
                u.amount += n;
                usage.save(u);
            }
        } catch (Exception e) {
            log.warn("Analytics drain failed: {}", e.toString());
        }
    }

    public Map<String, Object> report(int days) {
        days = Math.max(1, Math.min(days, 90));
        Instant since = Instant.now().minus(Duration.ofDays(Math.min(days, 14)));
        LocalDate from = LocalDate.now(ZONE).minusDays(days - 1L);

        // Include what has not been flushed yet so the numbers move live.
        drain();

        List<Device> all = devices.findAll();
        Map<String, Object> out = new LinkedHashMap<>();
        long online = all.stream().filter(d -> hub.isOnline(d.id)).count();
        long alerts = all.stream().filter(d -> hub.live(d.id).alert != null).count();
        long sessions = all.stream().mapToLong(d -> hub.live(d.id).activeSessions).sum();
        out.put("now", Map.of("total", all.size(), "online", online, "offline", all.size() - online,
                "alerts", alerts, "sessions", sessions));

        // Timeline, thinned to at most ~160 points.
        List<MetricSample> raw = samples.findByAtAfterOrderByAtAsc(since);
        int step = Math.max(1, (int) Math.ceil(raw.size() / 160.0));
        List<Map<String, Object>> timeline = new ArrayList<>();
        for (int i = 0; i < raw.size(); i += step) {
            List<MetricSample> g = raw.subList(i, Math.min(raw.size(), i + step));
            timeline.add(Map.of("t", g.get(g.size() - 1).at.toString(),
                    "online", Math.round(g.stream().mapToInt(x -> x.online).average().orElse(0) * 10) / 10.0,
                    "total", g.get(g.size() - 1).total,
                    "sessions", g.stream().mapToInt(x -> x.sessions).max().orElse(0),
                    "cpu", Math.round(g.stream().mapToDouble(x -> x.avgCpu).average().orElse(0) * 10) / 10.0));
        }
        out.put("timeline", timeline);

        List<UsageDaily> rows = usage.findByDayGreaterThanEqual(from);
        Map<String, double[]> perDay = new TreeMap<>(); // day -> [onlineHours, sessions, alerts]
        for (int i = 0; i < days; i++) perDay.put(from.plusDays(i).toString(), new double[3]);
        Map<String, Double> labHours = new TreeMap<>();
        Map<String, Double> apps = new HashMap<>();
        Map<String, Long> modes = new TreeMap<>();
        Map<String, Long> alertsByLab = new TreeMap<>();
        for (UsageDaily u : rows) {
            double[] d = perDay.get(u.day.toString());
            switch (u.metric) {
                case "online" -> { labHours.merge(u.lab, u.amount / 3600.0, Double::sum); if (d != null) d[0] += u.amount / 3600.0; }
                case "app" -> apps.merge(u.name, u.amount / 3600.0, Double::sum);
                case "session" -> { modes.merge(u.name, u.amount, Long::sum); if (d != null) d[1] += u.amount; }
                case "alert" -> { alertsByLab.merge(u.lab, u.amount, Long::sum); if (d != null) d[2] += u.amount; }
                default -> { }
            }
        }
        List<Map<String, Object>> dayList = new ArrayList<>();
        perDay.forEach((k, v) -> dayList.add(Map.of("day", k, "onlineHours", round(v[0]), "sessions", (long) v[1], "alerts", (long) v[2])));
        out.put("days", dayList);

        Map<String, Integer> labDevices = new TreeMap<>();
        Map<String, Integer> labOnline = new TreeMap<>();
        for (Device d : all) {
            labDevices.merge(lab(d.lab), 1, Integer::sum);
            if (hub.isOnline(d.id)) labOnline.merge(lab(d.lab), 1, Integer::sum);
        }
        Set<String> labNames = new TreeSet<>(labDevices.keySet());
        labNames.addAll(labHours.keySet());
        List<Map<String, Object>> labs = new ArrayList<>();
        for (String n : labNames) {
            int dev = labDevices.getOrDefault(n, 0);
            double hrs = labHours.getOrDefault(n, 0.0);
            labs.add(Map.of("lab", n, "devices", dev, "online", labOnline.getOrDefault(n, 0), "hours", round(hrs),
                    "alerts", alertsByLab.getOrDefault(n, 0L),
                    "utilization", dev == 0 ? 0 : round(Math.min(100, hrs / (dev * 24.0 * days) * 100))));
        }
        out.put("labs", labs);

        List<Map<String, Object>> topApps = apps.entrySet().stream()
                .sorted(Map.Entry.<String, Double>comparingByValue().reversed()).limit(10)
                .map(e -> Map.<String, Object>of("app", e.getKey(), "hours", round(e.getValue()))).toList();
        out.put("apps", topApps);
        out.put("sessionModes", modes);

        Instant cutoff = Instant.now().minus(Duration.ofDays(days));
        Map<String, Long> cmds = new TreeMap<>();
        commandRepo.findAll().stream().filter(c -> c.createdAt != null && c.createdAt.isAfter(cutoff))
                .forEach(c -> cmds.merge(c.action, 1L, Long::sum));
        out.put("commands", cmds);
        Map<String, Long> reqs = new TreeMap<>();
        requestRepo.findAll().forEach(r -> reqs.merge(r.status == null ? "PENDING" : r.status, 1L, Long::sum));
        out.put("requests", reqs);
        out.put("days_range", days);
        return out;
    }

    private static double round(double v) { return Math.round(v * 1000) / 1000.0; }
}
