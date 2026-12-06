package com.urdms.agent;

import com.sun.jna.platform.win32.User32;
import com.sun.jna.platform.win32.WinDef;
import com.sun.jna.ptr.IntByReference;
import oshi.hardware.CentralProcessor;
import oshi.hardware.GlobalMemory;
import oshi.software.os.OSProcess;
import oshi.software.os.OperatingSystem;

import java.awt.*;
import java.awt.image.BufferedImage;
import java.io.ByteArrayOutputStream;
import java.net.InetAddress;
import java.nio.file.Path;
import java.util.*;
import java.util.List;
import javax.imageio.IIOImage;
import javax.imageio.ImageIO;
import javax.imageio.ImageWriteParam;
import javax.imageio.ImageWriter;
import javax.imageio.stream.MemoryCacheImageOutputStream;

/** System stats (OSHI), foreground window (JNA) and screen thumbnails (AWT Robot). */
public final class SystemInfo {
    private static final oshi.SystemInfo SI = new oshi.SystemInfo();
    private static final CentralProcessor CPU = SI.getHardware().getProcessor();
    private static final GlobalMemory MEM = SI.getHardware().getMemory();
    private static final OperatingSystem OS = SI.getOperatingSystem();
    private static long[] prevTicks = CPU.getSystemCpuLoadTicks();
    private static Robot robot;

    private SystemInfo() {}

    public static String hostname() {
        String n = System.getenv("COMPUTERNAME");
        if (n != null && !n.isBlank()) return n;
        try { return InetAddress.getLocalHost().getHostName(); } catch (Exception e) { return "unknown"; }
    }

    public static String osName() { return OS.toString(); }

    /** CPU load since the previous call, 0..100. */
    public static synchronized double cpuPercent() {
        double load = CPU.getSystemCpuLoadBetweenTicks(prevTicks) * 100.0;
        prevTicks = CPU.getSystemCpuLoadTicks();
        return Math.round(load * 10) / 10.0;
    }

    public static long ramTotal() { return MEM.getTotal(); }

    public static long ramUsed() { return MEM.getTotal() - MEM.getAvailable(); }

    public static long uptimeSeconds() { return OS.getSystemUptime(); }

    /** @return {processName, windowTitle} of the foreground window, or nulls. */
    public static String[] foreground() {
        try {
            WinDef.HWND hwnd = User32.INSTANCE.GetForegroundWindow();
            if (hwnd == null) return new String[]{null, null};
            char[] buf = new char[512];
            int len = User32.INSTANCE.GetWindowText(hwnd, buf, buf.length);
            String title = len > 0 ? new String(buf, 0, len) : "";
            IntByReference pid = new IntByReference();
            User32.INSTANCE.GetWindowThreadProcessId(hwnd, pid);
            return new String[]{processName(pid.getValue()), title};
        } catch (Throwable t) {
            return new String[]{null, null};
        }
    }

    public static String processName(int pid) {
        Optional<String> cmd = ProcessHandle.of(pid).flatMap(h -> h.info().command());
        if (cmd.isPresent()) return Path.of(cmd.get()).getFileName().toString();
        OSProcess p = OS.getProcess(pid);
        return p == null ? "pid " + pid : p.getName() + (p.getName().toLowerCase(Locale.ROOT).endsWith(".exe") ? "" : ".exe");
    }

    /** Top processes by memory. */
    public static List<Map<String, Object>> processes(int limit) {
        List<Map<String, Object>> out = new ArrayList<>();
        for (OSProcess p : OS.getProcesses(null, OperatingSystem.ProcessSorting.RSS_DESC, limit)) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("pid", p.getProcessID());
            m.put("name", p.getName());
            m.put("memoryMb", p.getResidentSetSize() / (1024 * 1024));
            m.put("user", p.getUser());
            out.add(m);
        }
        return out;
    }

    /** Bounds of the whole virtual desktop (all monitors) in AWT (logical) coordinates. */
    public static Rectangle virtualDesktop() {
        Rectangle r = new Rectangle();
        for (GraphicsDevice gd : GraphicsEnvironment.getLocalGraphicsEnvironment().getScreenDevices()) {
            r = r.union(gd.getDefaultConfiguration().getBounds());
        }
        return r;
    }

    public static int monitorCount() {
        return GraphicsEnvironment.getLocalGraphicsEnvironment().getScreenDevices().length;
    }

    /** Small JPEG of the whole desktop, base64-encoded, for the console grid view. */
    public static synchronized String thumbnailBase64(int width, float quality) {
        try {
            if (robot == null) robot = new Robot();
            Rectangle area = virtualDesktop();
            BufferedImage full = robot.createScreenCapture(area);
            int h = Math.max(1, (int) Math.round(full.getHeight() * (width / (double) full.getWidth())));
            BufferedImage small = new BufferedImage(width, h, BufferedImage.TYPE_INT_RGB);
            Graphics2D g = small.createGraphics();
            g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR);
            g.setRenderingHint(RenderingHints.KEY_RENDERING, RenderingHints.VALUE_RENDER_QUALITY);
            g.drawImage(full, 0, 0, width, h, null);
            g.dispose();
            ByteArrayOutputStream bos = new ByteArrayOutputStream();
            ImageWriter w = ImageIO.getImageWritersByFormatName("jpeg").next();
            ImageWriteParam p = w.getDefaultWriteParam();
            p.setCompressionMode(ImageWriteParam.MODE_EXPLICIT);
            p.setCompressionQuality(quality);
            try (MemoryCacheImageOutputStream ios = new MemoryCacheImageOutputStream(bos)) {
                w.setOutput(ios);
                w.write(null, new IIOImage(small, null, null), p);
            } finally {
                w.dispose();
            }
            return Base64.getEncoder().encodeToString(bos.toByteArray());
        } catch (Exception e) {
            return null;
        }
    }
}
