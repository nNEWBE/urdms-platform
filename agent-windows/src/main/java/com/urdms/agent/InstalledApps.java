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
                      String uninstallString, String quietUninstallString, String scope, String displayIcon,
                      String appId) {
        App(String key, String name, String version, String publisher, String installLocation,
            String uninstallString, String quietUninstallString, String scope, String displayIcon) {
            this(key, name, version, publisher, installLocation, uninstallString, quietUninstallString, scope, displayIcon, null);
        }

        /** Microsoft Store / MSIX app (listed from the package list, started through its AppUserModelId). */
        boolean isStore() { return appId != null; }
    }

    private static final String UNINSTALL = "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall";

    private InstalledApps() {}

    public static List<App> scan() {
        Map<String, App> out = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
        read(WinReg.HKEY_LOCAL_MACHINE, "HKLM", WinNT.KEY_WOW64_64KEY, "machine-64", out);
        read(WinReg.HKEY_LOCAL_MACHINE, "HKLM32", WinNT.KEY_WOW64_32KEY, "machine-32", out);
        read(WinReg.HKEY_CURRENT_USER, "HKCU", 0, "user", out);
        try {
            for (App a : storeApps()) out.putIfAbsent(a.name() + "|" + a.version(), a);
        } catch (Throwable e) {
            Log.warn("Store app scan failed: " + e);
        }
        List<App> list = new ArrayList<>(out.values());
        Map<String, App> idx = new java.util.concurrent.ConcurrentHashMap<>();
        for (App a : list) idx.put(a.key().toLowerCase(Locale.ROOT), a);
        cache = idx;
        cacheAt = System.currentTimeMillis();
        return list;
    }

    private static volatile Map<String, App> cache = Map.of();
    private static volatile long cacheAt;
    private static final java.util.concurrent.ConcurrentHashMap<String, String> TARGETS = new java.util.concurrent.ConcurrentHashMap<>();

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
                if (name.matches(".*\\(KB\\d{6,}\\).*")) continue; // Windows updates registered without a parent
                String uninstall = str(v.get("UninstallString"));
                // Entries with no uninstall command at all are still installed software: list them (the console shows
                // that they cannot be removed silently) as long as they point at something real.
                if ((uninstall == null || uninstall.isBlank()) && str(v.get("DisplayIcon")) == null && str(v.get("InstallLocation")) == null) continue;
                App a = new App(rootName + "\\" + sk, name.trim(), str(v.get("DisplayVersion")), str(v.get("Publisher")),
                        str(v.get("InstallLocation")), uninstall, str(v.get("QuietUninstallString")), scope, str(v.get("DisplayIcon")));
                out.putIfAbsent(a.name() + "|" + a.version(), a);
            } catch (Exception ignored) { }
        }
    }

    // ------------------------------------------------------------------ Microsoft Store (MSIX) apps

    private static volatile List<App> storeCache = List.of();
    private static volatile long storeAt;

    /** Forget the cached Store list (after installing / removing one). */
    static void invalidateStore() { storeAt = 0; }

    /**
     * Store apps that have a Start-menu entry (frameworks, resource packs and non-removable system packages are left
     * out). Cached for 5 minutes because listing packages takes a couple of seconds.
     */
    static synchronized List<App> storeApps() {
        long now = System.currentTimeMillis();
        if (now - storeAt < 300_000L && storeAt != 0) return storeCache;
        String ps = "$ErrorActionPreference='SilentlyContinue'; [Console]::OutputEncoding=[Text.Encoding]::UTF8; "
                + "$map=@{}; foreach($a in (Get-StartApps)){ if($a.AppID -like '*!*'){ $f=$a.AppID.Split('!')[0]; if(-not $map.ContainsKey($f)){$map[$f]=$a} } } "
                + "$pk = if(" + (Autostart.isAdmin() ? "$true" : "$false") + "){Get-AppxPackage -AllUsers}else{Get-AppxPackage}; "
                + "$r=@($pk | Where-Object { -not $_.IsFramework -and -not $_.IsResourcePackage -and -not $_.NonRemovable -and $map.ContainsKey($_.PackageFamilyName) } | ForEach-Object { "
                + "[pscustomobject]@{full=$_.PackageFullName; name=$map[$_.PackageFamilyName].Name; aumid=$map[$_.PackageFamilyName].AppID; "
                + "version=$_.Version.ToString(); publisher=$_.Publisher; loc=$_.InstallLocation} }); ConvertTo-Json -InputObject $r -Compress";
        List<App> out = new ArrayList<>();
        try {
            String json = "";
            for (int attempt = 0; attempt < 2 && json.isEmpty(); attempt++) { // the package service sometimes answers empty the first time
                Process p = new ProcessBuilder("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps).redirectErrorStream(false)
                        .redirectError(ProcessBuilder.Redirect.DISCARD).start();
                byte[] bytes = p.getInputStream().readAllBytes();
                p.waitFor(60, java.util.concurrent.TimeUnit.SECONDS);
                json = new String(bytes, java.nio.charset.StandardCharsets.UTF_8).trim();
                if (json.equals("[]")) json = "";
            }
            if (json.isEmpty()) return storeCache;
            if (json.startsWith("\uFEFF")) json = json.substring(1);
            com.fasterxml.jackson.databind.JsonNode n = new com.fasterxml.jackson.databind.ObjectMapper().readTree(json.isEmpty() ? "[]" : json);
            Iterable<com.fasterxml.jackson.databind.JsonNode> items = n.isArray() ? n : List.of(n);
            for (com.fasterxml.jackson.databind.JsonNode i : items) {
                String full = i.path("full").asText(""), name = i.path("name").asText("");
                if (full.isEmpty() || name.isBlank()) continue;
                String pub = i.path("publisher").asText("");
                java.util.regex.Matcher m = java.util.regex.Pattern.compile("CN=([^,]+)").matcher(pub);
                if (m.find()) pub = m.group(1).replace("\"", "");
                String loc = i.path("loc").asText("");
                out.add(new App("HKCU\\APPX\\" + full, name.trim(), i.path("version").asText(null), pub, loc, null, null, "store",
                        storeLogo(loc), i.path("aumid").asText()));
            }
        } catch (Exception e) {
            Log.warn("Store app scan failed: " + e);
            return storeCache; // keep the last good list
        }
        storeCache = out;
        storeAt = now;
        return out;
    }

    /** The best (largest, transparent) tile logo of an MSIX package, or null. */
    static String storeLogo(String loc) {
        try {
            if (loc == null || loc.isBlank()) return null;
            java.nio.file.Path dir = java.nio.file.Path.of(loc);
            String xml = java.nio.file.Files.readString(dir.resolve("AppxManifest.xml"));
            String rel = null;
            for (String attr : new String[]{"Square44x44Logo", "Square150x150Logo", "Square71x71Logo", "Logo"}) {
                java.util.regex.Matcher m = java.util.regex.Pattern.compile("\\b" + attr + "=\"([^\"]+)\"").matcher(xml);
                if (m.find() && !m.group(1).startsWith("ms-resource")) { rel = m.group(1); break; }
            }
            if (rel == null) return null;
            java.nio.file.Path base = dir.resolve(rel.replace('/', '\\'));
            java.nio.file.Path folder = base.getParent();
            String file = base.getFileName().toString();
            String stem = file.contains(".") ? file.substring(0, file.lastIndexOf('.')) : file;
            if (folder == null || !java.nio.file.Files.isDirectory(folder)) return null;
            java.nio.file.Path best = null; long bestScore = -1;
            try (var ds = java.nio.file.Files.newDirectoryStream(folder, stem + "*.png")) {
                for (java.nio.file.Path f : ds) {
                    String fn = f.getFileName().toString().toLowerCase(Locale.ROOT);
                    long score = java.nio.file.Files.size(f);
                    if (fn.contains("contrast")) score /= 100;       // high-contrast variants look wrong
                    if (fn.contains("lightunplated")) score /= 4;      // made for light themes
                    if (fn.contains("altform-unplated")) score = score * 2; // transparent background looks best
                    if (score > bestScore) { bestScore = score; best = f; }
                }
            }
            if (best == null) { // manifest paths that do not match a file: take the biggest picture in the package
                try (var w = java.nio.file.Files.walk(dir.resolve("Assets"), 3)) {
                    best = w.filter(f -> f.toString().toLowerCase(Locale.ROOT).endsWith(".png"))
                            .filter(f -> !f.toString().toLowerCase(Locale.ROOT).contains("contrast"))
                            .max(Comparator.comparingLong(f -> { try { return java.nio.file.Files.size(f); } catch (Exception e) { return 0L; } })).orElse(null);
                } catch (Exception ignored) { }
            }
            return best == null ? null : best.toString();
        } catch (Exception e) {
            return null;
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
            m.put("installPath", installPath(a));
            m.put("scope", a.scope());
            m.put("iconKey", AppIcons.keyFor(a));
            m.put("launchable", launchTarget(a) != null);
            String exe = exeName(a);
            if (exe != null) m.put("exeName", exe);
            m.put("silentUninstall", a.isStore() || a.quietUninstallString() != null || isMsi(a.uninstallString()));
            list.add(m);
        }
        return list;
    }

    /** Looks an app up in the last list built for the console (up to 15 minutes old); scans only when it is not there. Fast. */
    public static Optional<App> byKey(String key) {
        if (key != null && System.currentTimeMillis() - cacheAt < 15 * 60_000L) {
            App a = cache.get(key.toLowerCase(Locale.ROOT));
            if (a != null) return Optional.of(a);
        }
        return byKeyFresh(key);
    }

    /** Always rescans (used to confirm that an uninstall really removed the app). */
    public static Optional<App> byKeyFresh(String key) {
        return scan().stream().filter(a -> a.key().equalsIgnoreCase(key)).findFirst();
    }

    static boolean isMsi(String s) { return s != null && s.toLowerCase(Locale.ROOT).contains("msiexec"); }

    /** Folder the app is installed in: the registered location, else the folder of its program or uninstaller. Null when unknown. */
    public static String installPath(App a) {
        try {
            String loc = a.installLocation();
            if (loc != null && !loc.isBlank()) {
                String l = loc.replace("\"", "").trim();
                if (java.nio.file.Files.isDirectory(java.nio.file.Path.of(l))) return l;
            }
            if (a.isStore()) return null;
            List<String> files = new ArrayList<>();
            String t = launchTarget(a);
            if (t != null && !t.toLowerCase(Locale.ROOT).endsWith(".lnk")) files.add(t);
            String ic = iconFile(a);
            if (ic != null) files.add(ic);
            for (String u : new String[]{a.uninstallString(), a.quietUninstallString()}) {
                if (u == null) continue;
                java.util.regex.Matcher m = java.util.regex.Pattern.compile("(?i)^\\s*\"?([a-z]:\\\\[^\"]*?\\.exe)").matcher(u);
                if (m.find()) files.add(m.group(1));
            }
            for (String f : files) {
                java.nio.file.Path p = java.nio.file.Path.of(f).getParent();
                if (p == null || !java.nio.file.Files.isDirectory(p)) continue;
                String d = p.toString().toLowerCase(Locale.ROOT);
                if (d.startsWith("c:\\windows") && !d.contains("program files")) continue; // shared system folders say nothing about the app
                return p.toString();
            }
        } catch (Exception ignored) { }
        return folderByName(a.name());
    }

    /** Last resort for MSI apps that register no folder: a Program Files (or per-user Programs) folder named like the app. */
    private static String folderByName(String appName) {
        StringBuilder keep = new StringBuilder();
        String[] words = appName.replaceAll("\\(.*?\\)", " ").trim().split("\\s+");
        for (int i = 0; i < words.length; i++) {
            if (i > 0 && words[i].matches("v?\\d+([._-]\\d+)*")) break;
            keep.append(words[i]);
        }
        String full = keep.toString().toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]", "");
        String first = words.length == 0 ? "" : words[0].toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]", "");
        if (full.length() < 4) return null;
        String la = System.getenv("LOCALAPPDATA");
        for (String root : new String[]{System.getenv("ProgramFiles"), System.getenv("ProgramFiles(x86)"), la == null ? null : la + "\\Programs"}) {
            if (root == null || !java.nio.file.Files.isDirectory(java.nio.file.Path.of(root))) continue;
            for (int depth = 1; depth <= 2; depth++) {
                try (var w = java.nio.file.Files.walk(java.nio.file.Path.of(root), depth)) {
                    var hit = w.filter(java.nio.file.Files::isDirectory).filter(d -> d.getNameCount() == java.nio.file.Path.of(root).getNameCount() + (int) 0 + 0 || true)
                            .filter(d -> {
                                String n = d.getFileName().toString().toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]", "");
                                return n.equals(full) || (n.length() >= 4 && (full.startsWith(n) || n.startsWith(full))) || (first.length() >= 5 && n.equals(first));
                            }).findFirst();
                    if (hit.isPresent()) return hit.get().toString();
                } catch (Exception ignored) { }
            }
        }
        return null;
    }

    private static java.nio.file.Path safePath(String raw) {
        if (raw == null || raw.isBlank()) return null;
        String s = raw.replace("\"", "").trim();
        if (s.isEmpty()) return null;
        String low = s.toLowerCase(Locale.ROOT);
        if (low.startsWith("shell:") || low.startsWith("http:") || low.startsWith("https:") || low.startsWith("ms-")) {
            return null;
        }
        try {
            return java.nio.file.Path.of(s);
        } catch (Exception e) {
            return null;
        }
    }

    /** Executable (or Start-menu shortcut) that starts this app, or null when none can be found. */
    public static String launchTarget(App a) {
        if (a.isStore()) return "shell:AppsFolder\\" + a.appId();
        String hit = TARGETS.get(a.key());
        if (hit != null) {
            if (hit.isEmpty()) return null;
            java.nio.file.Path hp = safePath(hit);
            if (hp != null && java.nio.file.Files.exists(hp)) return hit;
        }
        String t = findLaunchTarget(a);
        TARGETS.put(a.key(), t == null ? "" : t);
        return t;
    }

    private static String findLaunchTarget(App a) {
        String icon = iconFile(a);
        java.nio.file.Path iconPath = safePath(icon);
        if (icon != null && icon.toLowerCase(Locale.ROOT).endsWith(".exe") && !icon.toLowerCase(Locale.ROOT).contains("unins")
                && iconPath != null && java.nio.file.Files.isRegularFile(iconPath)) return iconPath.toString();
        java.nio.file.Path locDir = safePath(a.installLocation());
        if (locDir != null) {
            try (var ds = java.nio.file.Files.newDirectoryStream(locDir, "*.exe")) {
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
            java.nio.file.Path rootDir = safePath(root);
            if (rootDir == null) continue;
            try (var w = java.nio.file.Files.walk(rootDir, 3)) {
                var hit = w.filter(p -> {
                    String f = p.getFileName().toString().toLowerCase(Locale.ROOT);
                    return f.endsWith(".lnk") && (f.replace(".lnk", "").equals(nameLow) || nameLow.startsWith(f.replace(".lnk", "")) && f.length() > 8);
                }).findFirst();
                if (hit.isPresent()) return hit.get().toString();
            } catch (Exception ignored) { }
        }
        return null;
    }

    /** Best-effort main executable file name (e.g. Code.exe, idea64.exe) for Exam mode allowlists. */
    public static String exeName(App a) {
        try {
            String t = launchTarget(a);
            java.nio.file.Path tp = safePath(t);
            if (tp != null && t.toLowerCase(Locale.ROOT).endsWith(".exe")) {
                String fn = tp.getFileName().toString();
                String low = fn.toLowerCase(Locale.ROOT);
                if (!low.contains("unins") && !low.contains("setup") && !low.contains("crash")) return fn;
            }
            String icon = iconFile(a);
            java.nio.file.Path ip = safePath(icon);
            if (ip != null && icon.toLowerCase(Locale.ROOT).endsWith(".exe")) {
                String fn = ip.getFileName().toString();
                String low = fn.toLowerCase(Locale.ROOT);
                if (!low.contains("unins") && !low.contains("setup") && !low.contains("crash")) return fn;
            }
            java.nio.file.Path base = safePath(a.installLocation());
            if (base != null) {
                String want = a.name().toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]", "");
                java.nio.file.Path best = null;
                long bestScore = -1;
                for (java.nio.file.Path dir : new java.nio.file.Path[]{base, base.resolve("bin")}) {
                    if (!java.nio.file.Files.isDirectory(dir)) continue;
                    try (var ds = java.nio.file.Files.newDirectoryStream(dir, "*.exe")) {
                        for (java.nio.file.Path p : ds) {
                            String fn = p.getFileName().toString().toLowerCase(Locale.ROOT);
                            if (fn.contains("unins") || fn.contains("setup") || fn.contains("update") || fn.contains("crash")
                                    || fn.contains("helper") || fn.contains("elevat") || fn.contains("reporter")) continue;
                            String stem = fn.replaceAll("\\.exe$", "").replaceAll("[^a-z0-9]", "");
                            long score = java.nio.file.Files.size(p)
                                    + (want.contains(stem) || (!stem.isEmpty() && stem.contains(want)) ? (1L << 40) : 0);
                            if (score > bestScore) { bestScore = score; best = p; }
                        }
                    } catch (Exception ignored) { }
                }
                if (best != null) return best.getFileName().toString();
            }
        } catch (Exception ignored) { }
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
