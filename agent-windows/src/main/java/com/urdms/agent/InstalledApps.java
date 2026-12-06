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
                      String uninstallString, String quietUninstallString, String scope) {}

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
                        str(v.get("InstallLocation")), uninstall, str(v.get("QuietUninstallString")), scope);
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
            m.put("silentUninstall", a.quietUninstallString() != null || isMsi(a.uninstallString()));
            list.add(m);
        }
        return list;
    }

    public static Optional<App> byKey(String key) {
        return scan().stream().filter(a -> a.key().equalsIgnoreCase(key)).findFirst();
    }

    static boolean isMsi(String s) { return s != null && s.toLowerCase(Locale.ROOT).contains("msiexec"); }
}
