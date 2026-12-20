package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.sun.jna.Library;
import com.sun.jna.Native;
import com.sun.jna.Pointer;
import com.sun.jna.platform.win32.Kernel32;
import com.sun.jna.platform.win32.User32;
import com.sun.jna.platform.win32.WinDef;
import com.sun.jna.platform.win32.WinUser;
import com.sun.jna.ptr.IntByReference;

import java.awt.Robot;
import java.awt.event.KeyEvent;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * The live lock: every 400 ms it looks at the windows on screen, kills programs that are not on the allowed list,
 * keeps the allowed program in front and maximised, counts browser tabs, and a low-level
 * keyboard hook swallows Alt+Tab / Win key / Alt+F4 and friends. Everything it does is reported through the callback.
 */
public final class ExamEnforcer {
    public interface Reporter { void report(String type, String severity, String detail); }

    private static final Set<String> BROWSERS = Set.of("chrome.exe", "msedge.exe", "firefox.exe", "brave.exe", "opera.exe", "vivaldi.exe", "iexplore.exe");
    /** Programs that belong to Windows itself and must never be killed; their extra windows are closed instead. */
    private static final Set<String> SHELL = Set.of("explorer.exe", "dwm.exe", "csrss.exe", "winlogon.exe", "services.exe", "svchost.exe", "searchhost.exe",
            "searchapp.exe", "startmenuexperiencehost.exe", "shellexperiencehost.exe", "textinputhost.exe", "ctfmon.exe", "sihost.exe", "taskhostw.exe",
            "lockapp.exe", "runtimebroker.exe", "securityhealthsystray.exe", "fontdrvhost.exe", "widgets.exe", "widgetservice.exe", "consent.exe", "logonui.exe",
            "applicationframehost.exe", "systemsettings.exe", "msedgewebview2.exe", "smartscreen.exe", "pickerhost.exe", "shellhost.exe", "credentialuibroker.exe");
    /** GPU, hardware and OS HUD/overlay helpers that auto-respawn if killed; ignore passive/transparent windows and close rather than kill if interactive. */
    private static final Set<String> PASSIVE_OVERLAYS = Set.of("nvidia overlay.exe", "nvcontainer.exe", "nvsphelper64.exe", "nvdisplay.container.exe",
            "nvidia share.exe", "nvshare.exe", "amdow.exe", "amddvr.exe", "radeonsoftware.exe", "igfxem.exe", "igfxtray.exe", "gamebar.exe",
            "gamebarpresencewriter.exe", "crossdeviceresume.exe", "phoneexperiencehost.exe");

    private interface Dwm extends Library {
        Dwm I = init();
        static Dwm init() {
            try { return Native.load("dwmapi", Dwm.class); } catch (Throwable t) { return null; }
        }
        int DwmGetWindowAttribute(WinDef.HWND hwnd, int dwAttribute, IntByReference pvAttribute, int cbAttribute);
    }

    private static boolean isCloaked(WinDef.HWND hwnd) {
        if (Dwm.I == null) return false;
        try {
            IntByReference ref = new IntByReference();
            return Dwm.I.DwmGetWindowAttribute(hwnd, 14 /* DWMWA_CLOAKED */, ref, 4) == 0 && ref.getValue() != 0;
        } catch (Throwable t) {
            return false;
        }
    }
    /** Always killed on sight (unless the admin explicitly allows them), visible window or not. */
    static final Set<String> ALWAYS_BLOCKED = Set.of("cmd.exe", "powershell.exe", "pwsh.exe", "powershell_ise.exe", "wt.exe", "windowsterminal.exe",
            "taskmgr.exe", "regedit.exe", "mmc.exe", "msconfig.exe", "wsl.exe", "bash.exe", "mstsc.exe", "msra.exe", "quickassist.exe", "control.exe",
            "anydesk.exe", "teamviewer.exe", "rustdesk.exe", "discord.exe", "telegram.exe", "whatsapp.exe", "snippingtool.exe", "screenclippinghost.exe",
            "chatgpt.exe", "claude.exe", "copilot.exe", "perplexity.exe", "cursor.exe", "windsurf.exe", "ollama.exe", "ollama app.exe", "lm studio.exe");

    private final Set<String> allowed = new HashSet<>();
    private final Set<String> extraBlocked = new HashSet<>();
    private final List<String> aiTitleWords = List.of("chatgpt", "gemini", "claude", "copilot", "perplexity", "deepseek", "poe ", "grok", "character.ai", "meta ai");
    private final int maxTabs;
    private final boolean kiosk;
    private final boolean hideTaskbar;
    private final Reporter rep;
    private volatile boolean running;
    private Thread loop;
    private Thread hookThread;
    private WinUser.HHOOK hook;
    private final Map<String, Long> lastReport = new ConcurrentHashMap<>();
    private final long ownPid = ProcessHandle.current().pid();
    private volatile int tabCount = -1;
    private Process tabProc;
    private BufferedWriter tabIn;
    private BufferedReader tabOut;
    private boolean wasConnected = true;
    private long disconnectedSince;
    private boolean netReported;
    private final Set<Long> killed = ConcurrentHashMap.newKeySet();
    /**
     * Programs that were already open when the lock started are closed during the first sweep. That is the lock doing its
     * job, not something the student did, so they are collected here and reported once as an info event (no alarm).
     */
    private static final long STARTUP_GRACE_MS = 6000;
    private volatile long startedAt;
    private final Set<String> startupClosed = new java.util.concurrent.ConcurrentSkipListSet<>();
    private boolean startupReported;

    public ExamEnforcer(JsonNode st, Reporter rep) {
        this.rep = rep;
        for (JsonNode n : st.path("allowedApps")) {
            String exe = norm(n.asText());
            if (!exe.isEmpty()) allowed.add(exe);
        }
        // Automatically allow non-URL executables configured under "launch" so they are never killed at startup.
        for (JsonNode n : st.path("launch")) {
            List<String> parts = SoftwareOps.splitArgs(n.asText());
            if (!parts.isEmpty()) {
                String first = parts.get(0).replace("\"", "").trim();
                String low = first.toLowerCase(Locale.ROOT);
                if (low.startsWith("http://") || low.startsWith("https://")) {
                    // A start page opens in the default browser, so that browser must stay open or the page is killed at once.
                    String browser = ExamMode.defaultBrowserExe();
                    if (!browser.isEmpty()) allowed.add(browser);
                } else if (!first.isEmpty()) {
                    String exe = norm(first);
                    if (!exe.isEmpty()) allowed.add(exe);
                }
            }
        }
        for (JsonNode n : st.path("blockedApps")) {
            String exe = norm(n.asText());
            if (!exe.isEmpty()) extraBlocked.add(exe);
        }
        // Explicit admin allowlist always overrides default AI/block lists.
        extraBlocked.removeAll(allowed);
        maxTabs = st.path("maxTabs").asInt(0);
        kiosk = st.path("kiosk").asBoolean(true) && !allowed.isEmpty();
        // The Windows taskbar stays visible: blocking apps must only block those apps. Hiding it is opt-in only
        // (an explicit "hideTaskbar": true), because a hidden taskbar is easily left behind on the student PC.
        hideTaskbar = st.path("hideTaskbar").asBoolean(false);
    }

    private static String norm(String s) {
        s = s.trim().toLowerCase(Locale.ROOT);
        int sl = Math.max(s.lastIndexOf('\\'), s.lastIndexOf('/'));
        if (sl >= 0) s = s.substring(sl + 1);
        return s.endsWith(".exe") || s.isEmpty() ? s : s + ".exe";
    }

    public void start() {
        startedAt = System.currentTimeMillis();
        running = true;
        loop = new Thread(this::run, "exam-enforcer");
        loop.setDaemon(true);
        loop.start();
        hookThread = new Thread(this::keyboardHook, "exam-keyboard-hook");
        hookThread.setDaemon(true);
        hookThread.start();
    }

    public void stop() {
        running = false;
        try { if (hook != null) User32.INSTANCE.UnhookWindowsHookEx(hook); } catch (Throwable ignored) { }
        try { if (hookThreadId != 0) User32.INSTANCE.PostThreadMessage(hookThreadId, 0x0012 /* WM_QUIT */, null, null); } catch (Throwable ignored) { }
        if (tabProc != null) tabProc.destroyForcibly();
    }

    // ------------------------------------------------------------------ main loop

    private void run() {
        long tick = 0;
        while (running) {
            try {
                scanWindows();
                killBlockedProcesses();
                if (hideTaskbar) hideTaskbarNow();
                if (tick % 5 == 0 && maxTabs > 0) checkTabs();
                if (tick % 10 == 0) checkNetwork();
                if (!startupReported && !inStartup()) reportStartupCleanup();
            } catch (Throwable t) {
                Log.warn("Exam enforcer: " + t);
            }
            tick++;
            try { Thread.sleep(400); } catch (InterruptedException e) { return; }
        }
    }

    private boolean limited(String key, long ms) {
        long now = System.currentTimeMillis();
        Long last = lastReport.get(key);
        if (last != null && now - last < ms) return true;
        lastReport.put(key, now);
        return false;
    }

    private boolean isAllowed(String exe) { return allowed.contains(exe); }

    private boolean inStartup() { return System.currentTimeMillis() - startedAt < STARTUP_GRACE_MS; }

    private void reportStartupCleanup() {
        startupReported = true;
        if (startupClosed.isEmpty()) return;
        rep.report("STARTUP_CLEANUP", "info", "Closed programs that were open when the exam started: " + String.join(", ", startupClosed));
        startupClosed.clear();
    }

    /**
     * True when [pid] was spawned by an explicitly allowed app (e.g. IDE language server, helper dialog, or run child)
     * without crossing back up into Windows shell launchers like explorer.exe.
     */
    private boolean isDescendantOfAllowed(long pid) {
        if (allowed.isEmpty()) return false;
        Optional<ProcessHandle> cur = ProcessHandle.of(pid);
        for (int depth = 0; depth < 12 && cur.isPresent(); depth++) {
            Optional<ProcessHandle> par = cur.get().parent();
            if (par.isEmpty()) return false;
            String pexe = par.get().info().command().map(ExamEnforcer::norm).orElse("");
            if (pexe.isEmpty()) pexe = norm(SystemInfo.processName((int) par.get().pid()));
            if (SHELL.contains(pexe) || pexe.equals("wininit.exe") || pexe.equals("cmd.exe")) return false;
            if (allowed.contains(pexe)) return true;
            cur = par;
        }
        return false;
    }

    private boolean isBlockedExe(String exe) {
        if (allowed.contains(exe)) return false;
        return ALWAYS_BLOCKED.contains(exe) || extraBlocked.contains(exe);
    }

    private boolean isOwn(long pid) {
        if (pid == ownPid) return true;
        Optional<ProcessHandle> p = ProcessHandle.of(pid);
        while (p.isPresent()) { // children of the agent (e.g. the tab-count helper)
            Optional<ProcessHandle> par = p.get().parent();
            if (par.isEmpty()) return false;
            if (par.get().pid() == ownPid) return true;
            p = par;
        }
        return false;
    }

    private record Win(WinDef.HWND hwnd, long pid, String exe, String title, String cls, int w, int h) {}

    private List<Win> windows() {
        List<Win> out = new ArrayList<>();
        User32 u = User32.INSTANCE;
        u.EnumWindows((hwnd, data) -> {
            try {
                if (!u.IsWindowVisible(hwnd) || isCloaked(hwnd)) return true;
                int ex = u.GetWindowLong(hwnd, WinUser.GWL_EXSTYLE);
                // Ignore transparent click-through HUD/overlay windows (e.g. idle GeForce Overlay, FPS/notification layers).
                if ((ex & 0x00000020 /* WS_EX_TRANSPARENT */) != 0 && (ex & (0x08000000 /* WS_EX_NOACTIVATE */ | 0x00000080 /* WS_EX_TOOLWINDOW */)) != 0) {
                    return true;
                }
                char[] t = new char[256], c = new char[128];
                int tl = u.GetWindowText(hwnd, t, t.length);
                int cl = u.GetClassName(hwnd, c, c.length);
                WinDef.RECT r = new WinDef.RECT();
                u.GetWindowRect(hwnd, r);
                int w = r.right - r.left, h = r.bottom - r.top;
                String title = tl > 0 ? new String(t, 0, tl) : "";
                if (title.isEmpty() && (w < 200 || h < 200)) return true;
                IntByReference pid = new IntByReference();
                u.GetWindowThreadProcessId(hwnd, pid);
                String exe = SystemInfo.processName(pid.getValue()).toLowerCase(Locale.ROOT);
                // Skip non-activating background tool/overlay windows belonging to GPU/hardware services.
                if (PASSIVE_OVERLAYS.contains(exe) && (ex & (0x08000000 /* WS_EX_NOACTIVATE */ | 0x00000080 /* WS_EX_TOOLWINDOW */)) != 0) {
                    return true;
                }
                out.add(new Win(hwnd, pid.getValue() & 0xFFFFFFFFL, exe, title,
                        cl > 0 ? new String(c, 0, cl) : "", w, h));
            } catch (Throwable ignored) { }
            return true;
        }, null);
        return out;
    }

    private void scanWindows() {
        User32 u = User32.INSTANCE;
        List<Win> wins = windows();
        WinDef.HWND fg = u.GetForegroundWindow();
        Win allowedMain = null;
        boolean fgAllowed = false;
        for (Win w : wins) {
            if (isOwn(w.pid)) continue;
            if (!w.exe.endsWith(".exe")) continue;
            boolean shell = SHELL.contains(w.exe);
            boolean directAllow = isAllowed(w.exe);
            boolean childAllow = !directAllow && !shell && !isBlockedExe(w.exe) && isDescendantOfAllowed(w.pid);
            if (directAllow || childAllow) {
                if (directAllow && (allowedMain == null || (long) w.w * w.h > (long) allowedMain.w * allowedMain.h)) allowedMain = w;
                if (fg != null && fg.equals(w.hwnd)) fgAllowed = true;
                // Allowed apps may be minimised, restored and resized freely: every window that is not allowed is
                // closed or killed anyway, so a minimised exam app only shows the (empty) desktop.
                aiTitleCheck(w);
                continue;
            }
            if (PASSIVE_OVERLAYS.contains(w.exe)) {
                u.PostMessage(w.hwnd, 0x0010 /* WM_CLOSE */, null, null);
                continue;
            }
            if (shell) {
                // File Explorer windows, the Run dialog, Settings, Pickers, etc.: close them, never kill the shell itself.
                boolean explorerWindow = w.exe.equals("explorer.exe") && (w.cls.equals("CabinetWClass") || w.cls.equals("ExploreWClass") || w.cls.equals("#32770"));
                boolean uwp = w.exe.equals("applicationframehost.exe") || w.exe.equals("systemsettings.exe") || w.exe.equals("pickerhost.exe") || w.exe.equals("shellhost.exe");
                if ((explorerWindow || uwp) && !w.title.isEmpty() && !w.title.equals("Program Manager")) {
                    if (inStartup()) startupClosed.add(w.title + " (" + w.exe + ")");
                    else if (!limited("close" + w.title, 3000)) rep.report("APP_BLOCKED", "medium", "Closed " + (w.title.isEmpty() ? w.cls : w.title) + " (" + w.exe + ")");
                    u.PostMessage(w.hwnd, 0x0010 /* WM_CLOSE */, null, null);
                }
                continue;
            }
            if (!killed.add(w.pid)) continue; // already dealt with this process
            killProcess(w.pid, w.exe, "Window: " + (w.title.isBlank() ? w.cls : w.title));
        }
        // Kiosk: a foreign window took focus (one that is about to be closed, a dialog of another program, ...): put the
        // exam program back in front. The desktop, taskbar, Alt+Tab switcher and the agent's own windows do not count,
        // so a student can minimise the exam app, use the taskbar and switch between allowed apps. The window keeps
        // the size the student gave it; a minimised one is only restored.
        if (kiosk && !fgAllowed && allowedMain != null && fg != null && !isOwnWindow(fg) && !isShellSurface(fg) && !inStartup()) {
            if (!limited("focus", 4000)) rep.report("FOCUS_LOST", "low", "Focus left the exam program (" + describe(fg) + ") and was returned");
            if ((u.GetWindowLong(allowedMain.hwnd, WinUser.GWL_STYLE) & 0x20000000 /* WS_MINIMIZE */) != 0) {
                u.ShowWindow(allowedMain.hwnd, WinUser.SW_RESTORE);
            }
            u.SetForegroundWindow(allowedMain.hwnd);
        }
    }

    /** Window classes of the desktop, taskbars, Start/Alt+Tab hosts: having focus there is not leaving the exam. */
    private static final Set<String> SHELL_SURFACES = Set.of("Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd",
            "MultitaskingViewFrame", "XamlExplorerHostIslandWindow", "ForegroundStaging", "TaskListThumbnailWnd",
            "NotifyIconOverflowWindow", "TopLevelWindowForOverflowXamlIsland", "Windows.UI.Core.CoreWindow");

    private static boolean isShellSurface(WinDef.HWND h) {
        try {
            char[] c = new char[128];
            int n = User32.INSTANCE.GetClassName(h, c, c.length);
            return n > 0 && SHELL_SURFACES.contains(new String(c, 0, n));
        } catch (Throwable t) {
            return false;
        }
    }

    private boolean isOwnWindow(WinDef.HWND h) {
        IntByReference pid = new IntByReference();
        User32.INSTANCE.GetWindowThreadProcessId(h, pid);
        return pid.getValue() == ownPid;
    }

    private String describe(WinDef.HWND h) {
        IntByReference pid = new IntByReference();
        User32.INSTANCE.GetWindowThreadProcessId(h, pid);
        char[] t = new char[200];
        int n = User32.INSTANCE.GetWindowText(h, t, t.length);
        return SystemInfo.processName(pid.getValue()) + (n > 0 ? " - " + new String(t, 0, n) : "");
    }

    private void aiTitleCheck(Win w) {
        if (!BROWSERS.contains(w.exe)) return;
        String t = w.title.toLowerCase(Locale.ROOT);
        for (String k : aiTitleWords) {
            if (t.contains(k)) {
                if (!limited("ai" + w.pid, 3000)) rep.report("SITE_BLOCKED", "high", "Browser window title shows a blocked AI site: \"" + w.title + "\" (closed the tab)");
                closeTab(w.hwnd);
                return;
            }
        }
    }

    private void killBlockedProcesses() {
        ProcessHandle.allProcesses().forEach(ph -> {
            try {
                String exe = ph.info().command().map(c -> norm(c)).orElse("");
                if (exe.isEmpty() || isAllowed(exe)) return;
                if (!ALWAYS_BLOCKED.contains(exe) && !extraBlocked.contains(exe) && !exe.equals("shutdown.exe")) return;
                if (isOwn(ph.pid()) || !killed.add(ph.pid())) return;
                if (exe.equals("shutdown.exe")) {
                    rep.report("SHUTDOWN_ATTEMPT", "high", "A restart/shutdown command was started (shutdown.exe) and has been cancelled");
                    ph.destroyForcibly();
                    new ProcessBuilder("shutdown", "/a").start();
                    return;
                }
                killProcess(ph.pid(), exe, "process");
            } catch (Throwable ignored) { }
        });
    }

    private void killProcess(long pid, String exe, String how) {
        boolean ok = ProcessHandle.of(pid).map(ProcessHandle::destroyForcibly).orElse(false);
        if (!ok) { // another user's / elevated process: try the system tool
            try { new ProcessBuilder("taskkill", "/F", "/T", "/PID", String.valueOf(pid)).start(); } catch (Exception ignored) { }
        }
        if (inStartup()) { startupClosed.add(exe); return; }
        String type = exe.equals("taskmgr.exe") ? "TASKMGR_ATTEMPT" : (exe.equals("cmd.exe") || exe.contains("powershell") || exe.equals("pwsh.exe") || exe.equals("wt.exe")) ? "SHELL_ATTEMPT" : "APP_BLOCKED";
        rep.report(type, "high", "Killed " + exe + " (" + how + ")");
    }

    // ------------------------------------------------------------------ taskbar

    private void hideTaskbarNow() {
        User32 u = User32.INSTANCE;
        for (WinDef.HWND h : taskbars()) if (u.IsWindowVisible(h)) u.ShowWindow(h, WinUser.SW_HIDE);
    }

    /**
     * Makes every taskbar (main and one per extra monitor) visible again. Safe to call at any time: earlier agent
     * versions hid the taskbar during every exam, so this also runs when the agent starts and when an exam starts.
     */
    public static void showTaskbar() {
        try {
            User32 u = User32.INSTANCE;
            for (WinDef.HWND h : taskbars()) {
                if (!u.IsWindowVisible(h)) u.ShowWindow(h, WinUser.SW_SHOWNA);
            }
        } catch (Throwable t) {
            Log.warn("Show taskbar: " + t.getMessage());
        }
    }

    /** All top-level taskbar windows of the signed-in user's shell. FindWindow alone only returns the first secondary one. */
    private static List<WinDef.HWND> taskbars() {
        List<WinDef.HWND> out = new ArrayList<>();
        User32 u = User32.INSTANCE;
        u.EnumWindows((hwnd, data) -> {
            char[] c = new char[64];
            int n = u.GetClassName(hwnd, c, c.length);
            String cls = n > 0 ? new String(c, 0, n) : "";
            if (cls.equals("Shell_TrayWnd") || cls.equals("Shell_SecondaryTrayWnd")) out.add(hwnd);
            return true;
        }, null);
        return out;
    }

    // ------------------------------------------------------------------ browser tabs (UI Automation helper)

    private static final String TAB_SCRIPT = "Add-Type -AssemblyName UIAutomationClient; Add-Type -AssemblyName UIAutomationTypes;"
            + "$c=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::TabItem);"
            + "[Console]::Out.WriteLine('ready');[Console]::Out.Flush();"
            + "while(($l=[Console]::In.ReadLine()) -ne $null){$r=@();foreach($h in $l.Split(' ')){if($h){try{$e=[System.Windows.Automation.AutomationElement]::FromHandle([IntPtr][long]$h);"
            + "$r+=($h+':'+$e.FindAll([System.Windows.Automation.TreeScope]::Descendants,$c).Count)}catch{}}};[Console]::Out.WriteLine(($r -join ' '));[Console]::Out.Flush()}";

    private boolean tabHelper() {
        try {
            if (tabProc != null && tabProc.isAlive()) return true;
            tabProc = new ProcessBuilder("powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", TAB_SCRIPT).redirectErrorStream(true).start();
            tabIn = new BufferedWriter(new OutputStreamWriter(tabProc.getOutputStream(), StandardCharsets.UTF_8));
            tabOut = new BufferedReader(new InputStreamReader(tabProc.getInputStream(), StandardCharsets.UTF_8));
            tabOut.readLine(); // "ready"
            Log.info("Tab counter started");
            return true;
        } catch (Exception e) { Log.warn("Tab counter start failed: " + e); return false; }
    }

    private int lastTabs = 0;

    private void checkTabs() {
        List<Win> browsers = new ArrayList<>();
        for (Win w : windows()) {
            // Chrome/Edge: the top-level frame class; Firefox: MozillaWindowClass
            if (BROWSERS.contains(w.exe) && (w.cls.startsWith("Chrome_WidgetWin") || w.cls.equals("MozillaWindowClass")) && w.w > 300 && !w.title.isEmpty()) browsers.add(w);
        }
        if (browsers.isEmpty() || !tabHelper()) { tabCount = 0; return; }
        try {
            StringBuilder sb = new StringBuilder();
            for (Win w : browsers) sb.append(Pointer.nativeValue(w.hwnd.getPointer())).append(' ');
            tabIn.write(sb.toString().trim());
            tabIn.newLine();
            tabIn.flush();
            String line = tabOut.readLine();
            if (line == null) return;
            int total = 0;
            Map<Long, Integer> per = new HashMap<>();
            for (String p : line.trim().split(" ")) {
                String[] kv = p.split(":");
                if (kv.length == 2) { int n = Integer.parseInt(kv[1]); total += n; per.put(Long.parseLong(kv[0]), n); }
            }
            tabCount = total;
            if (total > maxTabs && total > 0) {
                // The newest tab is the active one: close it from the window that has the most tabs.
                Win target = browsers.get(0);
                int best = -1;
                for (Win w : browsers) { int n = per.getOrDefault(Pointer.nativeValue(w.hwnd.getPointer()), 0); if (n > best) { best = n; target = w; } }
                if (!limited("tabs", 1500)) rep.report("TAB_LIMIT", "high", "Opened tab/window #" + total + " (limit is " + maxTabs + "); the extra tab was closed");
                closeTab(target.hwnd);
            }
            lastTabs = total;
        } catch (Exception e) {
            Log.warn("Tab counter failed: " + e);
            if (tabProc != null) tabProc.destroyForcibly();
        }
    }

    private void closeTab(WinDef.HWND h) {
        try {
            User32.INSTANCE.SetForegroundWindow(h);
            Thread.sleep(80);
            Robot r = new Robot();
            r.keyPress(KeyEvent.VK_CONTROL);
            r.keyPress(KeyEvent.VK_W);
            r.keyRelease(KeyEvent.VK_W);
            r.keyRelease(KeyEvent.VK_CONTROL);
        } catch (Throwable ignored) { }
    }

    // ------------------------------------------------------------------ network

    private void checkNetwork() {
        ServerConnection c = AgentState.connection();
        if (c == null) return;
        boolean up = c.isConnected();
        long now = System.currentTimeMillis();
        if (!up) {
            if (wasConnected) { disconnectedSince = now; wasConnected = false; netReported = false; }
            if (!netReported && now - disconnectedSince > 6000) {
                netReported = true;
                rep.report("NETWORK_LOST", "high", "This PC lost its connection to the exam server (cable, Wi-Fi or agent disconnected)");
            }
        } else if (!wasConnected) {
            wasConnected = true;
            if (netReported) rep.report("NETWORK_RESTORED", "info", "Connection restored after " + (now - disconnectedSince) / 1000 + " s");
        }
    }

    // ------------------------------------------------------------------ keyboard hook

    private volatile int hookThreadId;

    private void keyboardHook() {
        User32 u = User32.INSTANCE;
        hookThreadId = Kernel32.INSTANCE.GetCurrentThreadId();
        WinUser.LowLevelKeyboardProc proc = (nCode, wParam, info) -> {
            if (nCode >= 0) {
                int msg = wParam.intValue();
                boolean down = msg == 0x0100 || msg == 0x0104;
                int vk = info.vkCode;
                boolean alt = (info.flags & 0x20) != 0;
                boolean ctrl = (u.GetAsyncKeyState(0x11) & 0x8000) != 0;
                boolean shift = (u.GetAsyncKeyState(0x10) & 0x8000) != 0;
                String why = null;
                if (vk == 0x5B || vk == 0x5C) why = "Windows key";
                else if (alt && vk == 0x09) why = "Alt+Tab";
                else if (alt && vk == 0x1B) why = "Alt+Esc";
                else if (alt && vk == 0x73) why = "Alt+F4";
                else if (alt && vk == 0x20) why = "Alt+Space";
                else if (ctrl && vk == 0x1B) why = "Ctrl+Esc";
                else if (ctrl && shift && vk == 0x1B) why = "Ctrl+Shift+Esc (Task Manager)";
                else if (ctrl && vk == 0x4E) why = "Ctrl+N (new window)";
                else if (ctrl && shift && vk == 0x4E) why = "Ctrl+Shift+N (private window)";
                else if (ctrl && shift && vk == 0x50) why = "Ctrl+Shift+P (private window)";
                else if (ctrl && vk == 0x54 && maxTabs > 0 && (maxTabs == 1 || tabCount >= maxTabs)) why = "Ctrl+T (new tab)";
                else if (vk == 0x7B && maxTabs > 0) why = null; // F12 handled by browser policy
                if (why != null) {
                    if (down && !limited("key" + why, 1500)) {
                        rep.report(why.startsWith("Ctrl+T") || why.startsWith("Ctrl+N") || why.startsWith("Ctrl+Shift+N") ? "NEW_TAB_BLOCKED" : "KEY_BLOCKED", "medium", why + " was blocked");
                    }
                    return new WinDef.LRESULT(1);
                }
            }
            return u.CallNextHookEx(hook, nCode, wParam, new WinDef.LPARAM(Pointer.nativeValue(info.getPointer())));
        };
        hook = u.SetWindowsHookEx(WinUser.WH_KEYBOARD_LL, proc, Kernel32.INSTANCE.GetModuleHandle(null), 0);
        if (hook == null) { Log.warn("Could not install the keyboard hook"); return; }
        WinUser.MSG msg = new WinUser.MSG();
        while (running && u.GetMessage(msg, null, 0, 0) > 0) {
            u.TranslateMessage(msg);
            u.DispatchMessage(msg);
        }
        u.UnhookWindowsHookEx(hook);
    }
}
