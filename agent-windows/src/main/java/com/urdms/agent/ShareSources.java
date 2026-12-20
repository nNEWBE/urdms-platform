package com.urdms.agent;

import com.sun.jna.Library;
import com.sun.jna.Memory;
import com.sun.jna.Native;
import com.sun.jna.platform.win32.GDI32;
import com.sun.jna.platform.win32.User32;
import com.sun.jna.platform.win32.WinDef;
import com.sun.jna.platform.win32.WinGDI;
import com.sun.jna.platform.win32.WinNT;
import com.sun.jna.platform.win32.WinUser;
import com.sun.jna.ptr.IntByReference;

import java.awt.*;
import java.awt.image.BufferedImage;
import java.awt.image.DataBufferInt;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * What a screen share can show: one monitor, or one application window. Lists both for the console
 * ({@code --list-sources}) and captures a single window with PrintWindow, so other windows on top of it
 * are not shown to the students.
 */
final class ShareSources {
    private ShareSources() {}

    /** {@code monitor:N} or {@code window:HWND}. */
    record Source(String kind, long value) {
        static Source parse(String s) {
            if (s == null || s.isBlank()) return new Source("monitor", -1);
            String[] p = s.trim().split(":", 2);
            try {
                long v = p.length > 1 ? Long.parseLong(p[1].trim()) : -1;
                return new Source("window".equalsIgnoreCase(p[0]) ? "window" : "monitor", v);
            } catch (NumberFormatException e) {
                return new Source("monitor", -1);
            }
        }

        boolean isWindow() { return "window".equals(kind); }

        @Override public String toString() { return kind + ":" + value; }
    }

    private interface User32x extends Library {
        User32x I = load();
        static User32x load() {
            try { return Native.load("user32", User32x.class); } catch (Throwable t) { return null; }
        }
        boolean IsIconic(WinDef.HWND h);
    }

    private interface Dwm extends Library {
        Dwm I = load();
        static Dwm load() {
            try { return Native.load("dwmapi", Dwm.class); } catch (Throwable t) { return null; }
        }
        int DwmGetWindowAttribute(WinDef.HWND hwnd, int attr, IntByReference out, int size);
        int DwmGetWindowAttribute(WinDef.HWND hwnd, int attr, WinDef.RECT out, int size);
    }

    static boolean windowsApi() {
        return System.getProperty("os.name", "").toLowerCase().contains("win");
    }

    /** Monitors (index, size, primary) and visible top-level application windows (hwnd, title). */
    static Map<String, Object> list() {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("event", "sources");
        List<Map<String, Object>> mons = new ArrayList<>();
        try {
            GraphicsEnvironment ge = GraphicsEnvironment.getLocalGraphicsEnvironment();
            GraphicsDevice def = ge.getDefaultScreenDevice();
            GraphicsDevice[] all = ge.getScreenDevices();
            for (int i = 0; i < all.length; i++) {
                GraphicsConfiguration gc = all[i].getDefaultConfiguration();
                Rectangle b = gc.getBounds();
                double sc = gc.getDefaultTransform().getScaleX();
                Map<String, Object> e = new LinkedHashMap<>();
                e.put("index", i);
                e.put("width", (int) Math.round(b.width * sc));
                e.put("height", (int) Math.round(b.height * sc));
                e.put("primary", all[i] == def);
                mons.add(e);
            }
        } catch (Throwable ignored) { }
        m.put("monitors", mons);
        List<Map<String, Object>> wins = new ArrayList<>();
        if (windowsApi()) {
            try {
                long self = ProcessHandle.current().pid();
                User32.INSTANCE.EnumWindows((h, data) -> {
                    try {
                        if (!User32.INSTANCE.IsWindowVisible(h)) return true;
                        if (User32.INSTANCE.GetWindow(h, new WinDef.DWORD(WinUser.GW_OWNER)) != null) return true;
                        int ex = User32.INSTANCE.GetWindowLong(h, WinUser.GWL_EXSTYLE);
                        if ((ex & 0x00000080 /* WS_EX_TOOLWINDOW */) != 0) return true;
                        if (cloaked(h)) return true;
                        char[] buf = new char[512];
                        int n = User32.INSTANCE.GetWindowText(h, buf, buf.length);
                        String title = new String(buf, 0, Math.max(0, n)).trim();
                        if (title.isEmpty() || title.equals("Program Manager")) return true;
                        IntByReference pid = new IntByReference();
                        User32.INSTANCE.GetWindowThreadProcessId(h, pid);
                        if (pid.getValue() == self) return true;
                        WinDef.RECT r = new WinDef.RECT();
                        User32.INSTANCE.GetWindowRect(h, r);
                        if (r.right - r.left < 80 || r.bottom - r.top < 60) {
                            if (!iconic(h)) return true; // tiny helper windows; minimized ones are still offered
                        }
                        Map<String, Object> e = new LinkedHashMap<>();
                        e.put("hwnd", com.sun.jna.Pointer.nativeValue(h.getPointer())); // handed back as window:<hwnd>
                        e.put("title", title.length() > 120 ? title.substring(0, 117) + "..." : title);
                        if (iconic(h)) e.put("minimized", true);
                        wins.add(e);
                    } catch (Throwable ignored) { }
                    return true;
                }, null);
            } catch (Throwable ignored) { }
        }
        m.put("windows", wins);
        return m;
    }

    static WinDef.HWND hwnd(long v) { return new WinDef.HWND(new com.sun.jna.Pointer(v)); }

    static boolean exists(long v) {
        try { return User32.INSTANCE.IsWindow(hwnd(v)); } catch (Throwable t) { return false; }
    }

    static boolean iconic(WinDef.HWND h) {
        try { return User32x.I != null && User32x.I.IsIconic(h); } catch (Throwable t) { return false; }
    }

    static boolean iconic(long v) { return iconic(hwnd(v)); }

    private static boolean cloaked(WinDef.HWND h) {
        if (Dwm.I == null) return false;
        try {
            IntByReference ref = new IntByReference();
            return Dwm.I.DwmGetWindowAttribute(h, 14 /* DWMWA_CLOAKED */, ref, 4) == 0 && ref.getValue() != 0;
        } catch (Throwable t) {
            return false;
        }
    }

    /** Window bounds in physical pixels without the invisible resize border (DWM extended frame). */
    static Rectangle bounds(long v) {
        WinDef.HWND h = hwnd(v);
        WinDef.RECT r = new WinDef.RECT();
        boolean ok = false;
        if (Dwm.I != null) {
            try { ok = Dwm.I.DwmGetWindowAttribute(h, 9 /* DWMWA_EXTENDED_FRAME_BOUNDS */, r, r.size()) == 0; } catch (Throwable ignored) { }
        }
        if (!ok && !User32.INSTANCE.GetWindowRect(h, r)) return null;
        return new Rectangle(r.left, r.top, r.right - r.left, r.bottom - r.top);
    }

    /**
     * The window's own pixels (PrintWindow with PW_RENDERFULLCONTENT, which also works for browsers and other
     * GPU-drawn windows on Windows 8.1+), cropped to its visible frame. Null when it cannot be captured.
     */
    static BufferedImage captureWindow(long v) {
        WinDef.HWND h = hwnd(v);
        WinDef.RECT wr = new WinDef.RECT();
        if (!User32.INSTANCE.GetWindowRect(h, wr)) return null;
        int w = wr.right - wr.left, ht = wr.bottom - wr.top;
        if (w <= 0 || ht <= 0 || (long) w * ht > 8_000L * 8_000L) return null;
        WinDef.HDC screen = User32.INSTANCE.GetDC(null);
        if (screen == null) return null;
        WinDef.HDC mem = GDI32.INSTANCE.CreateCompatibleDC(screen);
        WinDef.HBITMAP bmp = GDI32.INSTANCE.CreateCompatibleBitmap(screen, w, ht);
        WinNT.HANDLE old = GDI32.INSTANCE.SelectObject(mem, bmp);
        try {
            if (!User32.INSTANCE.PrintWindow(h, mem, 2 /* PW_RENDERFULLCONTENT */)) return null;
            WinGDI.BITMAPINFO bi = new WinGDI.BITMAPINFO();
            bi.bmiHeader.biWidth = w;
            bi.bmiHeader.biHeight = -ht; // top-down rows
            bi.bmiHeader.biPlanes = 1;
            bi.bmiHeader.biBitCount = 32;
            bi.bmiHeader.biCompression = WinGDI.BI_RGB;
            Memory px = new Memory((long) w * ht * 4);
            GDI32.INSTANCE.SelectObject(mem, old); // a bitmap must not be selected while GetDIBits reads it
            old = null;
            if (GDI32.INSTANCE.GetDIBits(screen, bmp, 0, ht, px, bi, WinGDI.DIB_RGB_COLORS) == 0) return null;
            BufferedImage img = new BufferedImage(w, ht, BufferedImage.TYPE_INT_RGB);
            int[] dst = ((DataBufferInt) img.getRaster().getDataBuffer()).getData();
            px.read(0, dst, 0, dst.length);
            Rectangle vis = bounds(v);
            if (vis != null) {
                int x = Math.max(0, vis.x - wr.left), y = Math.max(0, vis.y - wr.top);
                int cw = Math.min(w - x, vis.width), ch = Math.min(ht - y, vis.height);
                if (cw > 0 && ch > 0 && (cw < w || ch < ht)) img = img.getSubimage(x, y, cw, ch);
            }
            return img;
        } finally {
            if (old != null) GDI32.INSTANCE.SelectObject(mem, old);
            GDI32.INSTANCE.DeleteObject(bmp);
            GDI32.INSTANCE.DeleteDC(mem);
            User32.INSTANCE.ReleaseDC(null, screen);
        }
    }

    /** Cursor position in physical pixels (window capture works in physical pixels). */
    static Point cursorPhysical() {
        try {
            WinDef.POINT p = new WinDef.POINT();
            return User32.INSTANCE.GetCursorPos(p) ? new Point(p.x, p.y) : null;
        } catch (Throwable t) {
            return null;
        }
    }
}
