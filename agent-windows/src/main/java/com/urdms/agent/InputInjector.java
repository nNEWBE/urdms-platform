package com.urdms.agent;

import com.sun.jna.platform.win32.BaseTSD;
import com.sun.jna.platform.win32.User32;
import com.sun.jna.platform.win32.WinDef;
import com.sun.jna.platform.win32.WinUser;

import java.util.HashMap;
import java.util.Map;

/**
 * Injects mouse and keyboard input with Win32 SendInput.
 * Mouse coordinates are normalized (0..1) over the whole virtual desktop, which is exactly
 * what the screen capturer streams, so no DPI conversion is needed.
 */
public final class InputInjector {
    private static final int MOUSEEVENTF_MOVE = 0x0001, MOUSEEVENTF_LEFTDOWN = 0x0002, MOUSEEVENTF_LEFTUP = 0x0004,
            MOUSEEVENTF_RIGHTDOWN = 0x0008, MOUSEEVENTF_RIGHTUP = 0x0010, MOUSEEVENTF_MIDDLEDOWN = 0x0020,
            MOUSEEVENTF_MIDDLEUP = 0x0040, MOUSEEVENTF_WHEEL = 0x0800, MOUSEEVENTF_HWHEEL = 0x01000,
            MOUSEEVENTF_VIRTUALDESK = 0x4000, MOUSEEVENTF_ABSOLUTE = 0x8000;
    private static final int KEYEVENTF_EXTENDEDKEY = 0x0001, KEYEVENTF_KEYUP = 0x0002, KEYEVENTF_UNICODE = 0x0004;

    /** USB HID usage (keyboard page 0x07) -> Windows virtual-key code. */
    private static final Map<Integer, Integer> HID_TO_VK = new HashMap<>();
    /** VKs that need KEYEVENTF_EXTENDEDKEY. */
    private static final java.util.Set<Integer> EXTENDED = java.util.Set.of(
            0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, // PgUp..Down, Ins, Del
            0xA3, 0xA5, 0x5B, 0x5C, 0x5D, 0x6F, 0x2C, 0x90);             // RCtrl, RAlt, Win, Apps, NumDiv, PrtSc, NumLock

    static {
        for (int i = 0; i < 26; i++) HID_TO_VK.put(0x04 + i, 'A' + i);          // a..z
        for (int i = 0; i < 9; i++) HID_TO_VK.put(0x1E + i, '1' + i);           // 1..9
        HID_TO_VK.put(0x27, (int) '0');
        int[][] m = {
            {0x28, 0x0D}, {0x29, 0x1B}, {0x2A, 0x08}, {0x2B, 0x09}, {0x2C, 0x20}, // Enter Esc Back Tab Space
            {0x2D, 0xBD}, {0x2E, 0xBB}, {0x2F, 0xDB}, {0x30, 0xDD}, {0x31, 0xDC}, // - = [ ] \
            {0x33, 0xBA}, {0x34, 0xDE}, {0x35, 0xC0}, {0x36, 0xBC}, {0x37, 0xBE}, {0x38, 0xBF}, // ; ' ` , . /
            {0x39, 0x14}, {0x46, 0x2C}, {0x47, 0x91}, {0x48, 0x13},               // Caps PrtSc Scroll Pause
            {0x49, 0x2D}, {0x4A, 0x24}, {0x4B, 0x21}, {0x4C, 0x2E}, {0x4D, 0x23}, {0x4E, 0x22}, // Ins Home PgUp Del End PgDn
            {0x4F, 0x27}, {0x50, 0x25}, {0x51, 0x28}, {0x52, 0x26},               // Right Left Down Up
            {0x53, 0x90}, {0x54, 0x6F}, {0x55, 0x6A}, {0x56, 0x6D}, {0x57, 0x6B}, {0x58, 0x0D}, // NumLock / * - + Enter
            {0x59, 0x61}, {0x5A, 0x62}, {0x5B, 0x63}, {0x5C, 0x64}, {0x5D, 0x65}, {0x5E, 0x66},
            {0x5F, 0x67}, {0x60, 0x68}, {0x61, 0x69}, {0x62, 0x60}, {0x63, 0x6E},  // Num1..9 0 .
            {0x65, 0x5D},                                                          // Apps/Menu
            {0xE0, 0xA2}, {0xE1, 0xA0}, {0xE2, 0xA4}, {0xE3, 0x5B},               // LCtrl LShift LAlt LWin
            {0xE4, 0xA3}, {0xE5, 0xA1}, {0xE6, 0xA5}, {0xE7, 0x5C},               // RCtrl RShift RAlt RWin
        };
        for (int[] e : m) HID_TO_VK.put(e[0], e[1]);
        for (int i = 0; i < 12; i++) HID_TO_VK.put(0x3A + i, 0x70 + i);         // F1..F12
    }

    private InputInjector() {}

    private static void send(WinUser.INPUT in) {
        User32.INSTANCE.SendInput(new WinDef.DWORD(1), (WinUser.INPUT[]) in.toArray(1), in.size());
    }

    private static WinUser.INPUT mouse(int dx, int dy, int data, int flags) {
        WinUser.INPUT in = new WinUser.INPUT();
        in.type = new WinDef.DWORD(WinUser.INPUT.INPUT_MOUSE);
        in.input.setType("mi");
        in.input.mi.dx = new WinDef.LONG(dx);
        in.input.mi.dy = new WinDef.LONG(dy);
        in.input.mi.mouseData = new WinDef.DWORD(data);
        in.input.mi.dwFlags = new WinDef.DWORD(flags);
        in.input.mi.time = new WinDef.DWORD(0);
        in.input.mi.dwExtraInfo = new BaseTSD.ULONG_PTR(0);
        return in;
    }

    /** x, y in 0..1 across the virtual desktop. */
    public static void move(double x, double y) {
        int ax = (int) Math.round(clamp(x) * 65535);
        int ay = (int) Math.round(clamp(y) * 65535);
        send(mouse(ax, ay, 0, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK));
    }

    /** button: 0 = left, 1 = middle, 2 = right (W3C numbering). */
    public static void button(int button, boolean down) {
        int f = switch (button) {
            case 1 -> down ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP;
            case 2 -> down ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP;
            default -> down ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP;
        };
        send(mouse(0, 0, 0, f));
    }

    /** Wheel units (120 = one notch) not yet sent, per axis; see {@link #wheel}. */
    private static double wheelRestX, wheelRestY;

    /**
     * dy > 0 scrolls down (browser convention); dx > 0 scrolls right. Values are viewer pixels.
     *
     * <p>A mouse wheel arrives as one large step per notch (60-120 px depending on the viewer) and
     * keeps the familiar one-notch-per-click feel. A touchpad arrives as many small steps; those are
     * passed on as fractional wheel units (Windows supports deltas below 120), with the remainder
     * carried over, so two-finger scrolling is smooth instead of jumping a full notch per event.
     */
    public static synchronized void wheel(double dx, double dy) {
        int y = wheelUnits(dy, true);
        if (y != 0) send(mouse(0, 0, -y, MOUSEEVENTF_WHEEL));
        int x = wheelUnits(dx, false);
        if (x != 0) send(mouse(0, 0, x, MOUSEEVENTF_HWHEEL));
    }

    private static int wheelUnits(double px, boolean vertical) {
        if (px == 0) return 0;
        if (Math.abs(px) >= 50) {
            // Discrete wheel notch: whole notches, at least one.
            if (vertical) wheelRestY = 0; else wheelRestX = 0;
            int notches = Math.max(1, (int) Math.round(Math.abs(px) / 100.0));
            return (px > 0 ? 1 : -1) * 120 * notches;
        }
        double total = px * 1.2 + (vertical ? wheelRestY : wheelRestX);
        int whole = (int) total;
        if (vertical) wheelRestY = total - whole; else wheelRestX = total - whole;
        return whole;
    }

    private static WinUser.INPUT key(int vk, int scan, int flags) {
        WinUser.INPUT in = new WinUser.INPUT();
        in.type = new WinDef.DWORD(WinUser.INPUT.INPUT_KEYBOARD);
        in.input.setType("ki");
        in.input.ki.wVk = new WinDef.WORD(vk);
        in.input.ki.wScan = new WinDef.WORD(scan);
        in.input.ki.dwFlags = new WinDef.DWORD(flags);
        in.input.ki.time = new WinDef.DWORD(0);
        in.input.ki.dwExtraInfo = new BaseTSD.ULONG_PTR(0);
        return in;
    }

    /** Physical key press/release identified by USB HID usage (low 16 bits used). */
    public static boolean hidKey(long hidUsage, boolean down) {
        Integer vk = HID_TO_VK.get((int) (hidUsage & 0xFFFF));
        if (vk == null) return false;
        int scan = User32.INSTANCE.MapVirtualKeyEx(vk, 0 /* MAPVK_VK_TO_VSC */, null);
        int flags = (down ? 0 : KEYEVENTF_KEYUP) | (EXTENDED.contains(vk) ? KEYEVENTF_EXTENDEDKEY : 0);
        send(key(vk, scan, flags));
        return true;
    }

    /** Types arbitrary Unicode text (used by mobile soft keyboards). */
    public static void text(String s) {
        if (s == null) return;
        if (s.length() > 2000) s = s.substring(0, 2000);
        for (char c : s.toCharArray()) {
            if (c == '\n') { tap(0x0D); continue; }
            send(key(0, c, KEYEVENTF_UNICODE));
            send(key(0, c, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP));
        }
    }

    /** Press and release one virtual key. */
    public static void tap(int vk) {
        send(key(vk, 0, 0));
        send(key(vk, 0, KEYEVENTF_KEYUP));
    }

    /** Ctrl/Shift/Alt/Win + key shortcut by virtual key codes, e.g. combo(0xA2, 'C'). */
    public static void combo(int... vks) {
        for (int vk : vks) send(key(vk, 0, EXTENDED.contains(vk) ? KEYEVENTF_EXTENDEDKEY : 0));
        for (int i = vks.length - 1; i >= 0; i--)
            send(key(vks[i], 0, KEYEVENTF_KEYUP | (EXTENDED.contains(vks[i]) ? KEYEVENTF_EXTENDEDKEY : 0)));
    }

    private static double clamp(double v) { return Math.max(0, Math.min(1, v)); }
}
