package com.urdms.server.web;

import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.io.File;
import java.lang.management.ManagementFactory;
import java.lang.management.OperatingSystemMXBean;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.Map;

/** Host resource usage (CPU load, RAM, swap, disk, uptime) for the admin "Server" page. Read-only, ADMIN only. */
@RestController
@RequestMapping("/api/admin")
public class SystemController {

    @GetMapping("/system")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> system() {
        Map<String, Object> out = new LinkedHashMap<>();
        OperatingSystemMXBean os = ManagementFactory.getOperatingSystemMXBean();
        int cores = os.getAvailableProcessors();
        double load = os.getSystemLoadAverage();
        Map<String, Long> mem = meminfo();
        long memTotal = mem.getOrDefault("MemTotal", 0L), memAvail = mem.getOrDefault("MemAvailable", 0L);
        long swapTotal = mem.getOrDefault("SwapTotal", 0L), swapFree = mem.getOrDefault("SwapFree", 0L);
        File root = new File(File.separator);
        Runtime rt = Runtime.getRuntime();

        out.put("cores", cores);
        out.put("load1", load < 0 ? null : load);
        out.put("memTotalMb", memTotal / 1024);
        out.put("memUsedMb", (memTotal - memAvail) / 1024);
        out.put("memAvailableMb", memAvail / 1024);
        out.put("swapTotalMb", swapTotal / 1024);
        out.put("swapUsedMb", (swapTotal - swapFree) / 1024);
        out.put("diskTotalGb", round(root.getTotalSpace() / 1e9));
        out.put("diskFreeGb", round(root.getUsableSpace() / 1e9));
        out.put("jvmHeapUsedMb", (rt.totalMemory() - rt.freeMemory()) / (1024 * 1024));
        out.put("jvmHeapMaxMb", rt.maxMemory() / (1024 * 1024));
        out.put("uptimeSeconds", uptime());
        out.put("os", System.getProperty("os.name"));
        return out;
    }

    private static double round(double v) { return Math.round(v * 10) / 10.0; }

    /** /proc/meminfo in kB (Linux only; empty elsewhere). */
    private static Map<String, Long> meminfo() {
        Map<String, Long> m = new LinkedHashMap<>();
        try {
            for (String line : Files.readAllLines(Path.of("/proc/meminfo"))) {
                String[] p = line.split("[: ]+");
                if (p.length >= 2) m.put(p[0], Long.parseLong(p[1]));
            }
        } catch (Exception ignored) { }
        return m;
    }

    private static long uptime() {
        try {
            return (long) Double.parseDouble(Files.readString(Path.of("/proc/uptime")).split(" ")[0]);
        } catch (Exception e) {
            return ManagementFactory.getRuntimeMXBean().getUptime() / 1000;
        }
    }
}
