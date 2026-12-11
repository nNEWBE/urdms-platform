package com.urdms.agent;

import com.sun.jna.platform.win32.Advapi32Util;
import com.sun.jna.platform.win32.WinNT;
import com.sun.jna.platform.win32.WinReg;

import java.util.*;

/**
 * Reads installed applications from the Windows "Uninstall" registry keys
 * (HKLM 64-bit, HKLM 32-bit/WOW6432Node, HKCU). Read-only.
 */
public final class InstalledApps {
    public record App(String key, String name, String version, String publisher, String installLocation,
                      String uninstallString, String quietUninstallString, String scope, String displayIcon) {}

    private static final String UNINSTALL = "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall";

    private InstalledApps() {}

    public static List<App> scan() {
        Map<String, App> out = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
        read(WinReg.HKEY_LOCAL_MACHINE, "HKLM", WinNT.KEY_WOW64_64KEY, "machine-64", out);
        read(WinReg.HKEY_LOCAL_MACHINE, "HKLM32", WinNT.KEY_WOW64_32KEY, "machine-32", out);
        read(WinReg.HKEY_CURRENT_USER, "HKCU", 0, "user", out);
        return new ArrayList<>(out.values());
    }

    private static void read(WinReg.HKEY root, String rootName, int wow, String scope, Map<String, App> out) {
        String[] subkeys;
        try {
            subkeys = Advapi32Util.registryGetKeys(root, UNINSTALL, wow);
        } catch (Exception e) {
            return;
        }
        for (String sk : subkeys) {
            String path = UNINSTALL + "\\" + sk;
            try {
                Map<String, Object> v = Advapi32Util.registryGetValues(root, path, wow);
                String name = str(v.get("DisplayName"));
                if (name == null || name.isBlank()) continue;
                if (v.get("SystemComponent") instanceof Integer i && i == 1) continue;
                if (str(v.get("ParentKeyName")) != null) continue; // updates/patches
                String uninstall = str(v.get("UninstallString"));
                if (uninstall == null) continue;
                App a = new App(rootName + "\\" + sk, name.trim(), str(v.get("DisplayVersion")), str(v.get("Publisher")),
                        str(v.get("InstallLocation")), uninstall, str(v.get("QuietUninstallString")), scope, str(v.get("DisplayIcon")));
                out.putIfAbsent(a.name() + "|" + a.version(), a);
            } catch (Exception ignored) { }
        }
    }

    private static String str(Object o) { return o == null ? null : o.toString(); }

    /** Summary for the console (no raw uninstall command lines). */
    public static List<Map<String, Object>> summary() {
        List<Map<String, Object>> list = new ArrayList<>();
        for (App a : scan()) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("appKey", a.key());
            m.put("name", a.name());
            m.put("version", a.version());
            m.put("publisher", a.publisher());
            m.put("installLocation", a.installLocation());
            m.put("scope", a.scope());
            m.put("iconKey", AppIcons.keyFor(a));
            m.put("launchable", launchTarget(a) != null);
            m.put("silentUninstall", a.quietUninstallString() != null || isMsi(a.uninstallString()));
            list.add(m);
        }
        return list;
    }

    public static Optional<App> byKey(String key) {
        return scan().stream().filter(a -> a.key().equalsIgnoreCase(key)).findFirst();
    }

    static boolean isMsi(String s) { return s != null && s.toLowerCase(Locale.ROOT).contains("msiexec"); }

    /** Executable (or Start-menu shortcut) that starts this app, or null when none can be found. */
    public static String launchTarget(App a) {
        String icon = iconFile(a);
        if (icon != null && icon.toLowerCase(Locale.ROOT).endsWith(".exe") && !icon.toLowerCase(Locale.ROOT).contains("unins")
                && java.nio.file.Files.isRegularFile(java.nio.file.Path.of(icon))) return icon;
        String loc = a.installLocation();
        if (loc != null && !loc.isBlank()) {
            try (var ds = java.nio.file.Files.newDirectoryStream(java.nio.file.Path.of(loc.replace("\"", "")), "*.exe")) {
                String want = a.name().toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]", "");
                java.nio.file.Path best = null; long bestSize = -1;
                for (java.nio.file.Path p : ds) {
                    String fn = p.getFileName().toString().toLowerCase(Locale.ROOT);
                    if (fn.contains("unins") || fn.contains("setup") || fn.contains("update") || fn.contains("crash")) continue;
                    String stem = fn.replaceAll("\\.exe$", "").replaceAll("[^a-z0-9]", "");
                    long sz = java.nio.file.Files.size(p) + (want.contains(stem) || stem.contains(want) ? (1L << 40) : 0);
                    if (sz > bestSize) { bestSize = sz; best = p; }
                }
                if (best != null) return best.toString();
            } catch (Exception ignored) { }
        }
        // Start-menu shortcut named like the app
        String nameLow = a.name().toLowerCase(Locale.ROOT);
        String pd = System.getenv("ProgramData"), ad = System.getenv("APPDATA");
        for (String root : new String[]{pd == null ? null : pd + "\\Microsoft\\Windows\\Start Menu\\Programs", ad == null ? null : ad + "\\Microsoft\\Windows\\Start Menu\\Programs"}) {
            if (root == null) continue;
            try (var w = java.nio.file.Files.walk(java.nio.file.Path.of(root), 3)) {
                var hit = w.filter(p -> {
                    String f = p.getFileName().toString().toLowerCase(Locale.ROOT);
                    return f.endsWith(".lnk") && (f.replace(".lnk", "").equals(nameLow) || nameLow.startsWith(f.replace(".lnk", "")) && f.length() > 8);
                }).findFirst();
                if (hit.isPresent()) return hit.get().toString();
            } catch (Exception ignored) { }
        }
        return null;
    }

    /** The file the app's DisplayIcon points at (without ",index" and quotes), or null. */
    public static String iconFile(App a) {
        String s = a.displayIcon();
        if (s == null || s.isBlank()) return null;
        s = s.trim();
        if (s.startsWith("\"")) { int e = s.indexOf('"', 1); if (e > 0) s = s.substring(1, e); }
        else { int c = s.lastIndexOf(','); if (c > 2) s = s.substring(0, c); }
        return s.replace("\"", "").trim();
    }
}
