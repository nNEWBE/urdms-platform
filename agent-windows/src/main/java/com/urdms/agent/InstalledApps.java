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
        List<String> running = runningPaths();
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
            String exe = exeName(a, running);
            if (exe != null) m.put("exeName", exe);
            else if (noProgram(a)) m.put("noProgram", true);
            List<String> suite = suiteExes(a);
            if (suite.size() > 1) m.put("exeNames", suite); // Office: Word, Excel, PowerPoint, ... allowed together
            m.put("silentUninstall", a.isStore() || a.quietUninstallString() != null || isMsi(a.uninstallString()));
            list.add(m);
        }
        return list;
    }

    /** Full paths of the programs running now (this user's; others' paths are hidden), to match apps to their exe. */
    static List<String> runningPaths() {
        List<String> out = new ArrayList<>();
        try {
            ProcessHandle.allProcesses().forEach(ph -> ph.info().command().ifPresent(out::add));
        } catch (Exception ignored) { }
        return out;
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
        List<String> links = startMenuLinks(a);
        return links.isEmpty() ? null : links.get(0);
    }

    /**
     * Start-menu shortcuts named like the app, best first: "Notepad++" for "Notepad++ (x64)", "7-Zip File Manager"
     * for "7-Zip 26.06", "OneDrive" for "Microsoft OneDrive". Uninstall / readme / website links are left out.
     */
    static List<String> startMenuLinks(App a) {
        String nameLow = a.name().toLowerCase(Locale.ROOT);
        String want = normName(a.name());
        String wantShort = want.startsWith("microsoft") ? want.substring(9) : want;
        String pd = System.getenv("ProgramData"), ad = System.getenv("APPDATA");
        TreeMap<Integer, List<String>> ranked = new TreeMap<>();
        for (String root : new String[]{pd == null ? null : pd + "\\Microsoft\\Windows\\Start Menu\\Programs", ad == null ? null : ad + "\\Microsoft\\Windows\\Start Menu\\Programs"}) {
            java.nio.file.Path rootDir = safePath(root);
            if (rootDir == null || !java.nio.file.Files.isDirectory(rootDir)) continue;
            try (var w = java.nio.file.Files.walk(rootDir, 3)) {
                w.forEach(p -> {
                    String f = p.getFileName().toString().toLowerCase(Locale.ROOT);
                    if (!f.endsWith(".lnk")) return;
                    String stem = f.substring(0, f.length() - 4);
                    if (stem.matches(".*(uninstall|readme|help|website|documentation|manual|release notes|command prompt|license).*")) return;
                    String n = normName(stem);
                    int rank;
                    if (stem.equals(nameLow) || n.equals(want)) rank = 0;
                    else if (nameLow.startsWith(stem) && f.length() > 8) rank = 1;
                    else if (want.length() >= 4 && n.length() >= 4 && (n.startsWith(want) || want.startsWith(n))) rank = 2;
                    else if (wantShort.length() >= 5 && n.equals(wantShort)) rank = 3;
                    else return;
                    ranked.computeIfAbsent(rank, k -> new ArrayList<>()).add(p.toString());
                });
            } catch (Exception ignored) { }
        }
        List<String> out = new ArrayList<>();
        ranked.values().forEach(out::addAll);
        return out;
    }

    /**
     * Best-effort main executable file name (e.g. Code.exe, idea64.exe, claude.exe) for Exam mode allowlists. Tries,
     * in order: the Store package manifest, the launch target (a Start-menu shortcut is followed to its program),
     * the registered icon, a running process inside the app's folder, then the most likely program in that folder
     * (a few levels deep, preferring names like the app's).
     */
    public static String exeName(App a) { return exeName(a, List.of()); }

    static String exeName(App a, List<String> runningPaths) {
        try {
            if (a.isStore()) {
                String e = storeExe(a);
                if (e != null) return e;
            }
            if (noProgram(a)) return null;
            List<String> suite = suiteExes(a);
            if (!suite.isEmpty()) return suite.get(0);
            String t = launchTarget(a);
            if (t != null && t.toLowerCase(Locale.ROOT).endsWith(".lnk")) t = ShellLinks.target(t);
            String fn = programName(t);
            if (fn != null) return fn;
            fn = programName(iconFile(a));
            if (fn != null) return fn;
            for (String l : startMenuLinks(a)) {
                fn = programName(ShellLinks.target(l));
                if (fn != null) return fn;
            }
            String dir = installPath(a);
            if (dir != null && isInstallerCache(dir)) dir = folderByName(a.name());
            if (dir == null || dir.isBlank()) return null;
            String d = dir.toLowerCase(Locale.ROOT).replaceAll("[\\\\/]+$", "") + "\\";
            String want = normName(a.name());
            for (String rp : runningPaths) {
                if (rp == null || !rp.toLowerCase(Locale.ROOT).startsWith(d)) continue;
                String r = programName(rp);
                if (r == null) continue;
                String stem = normName(r.substring(0, r.length() - 4));
                if (stem.length() >= 3 && (want.contains(stem) || stem.contains(want))) return r; // a running program named like the app
            }
            java.nio.file.Path best = bestExeIn(java.nio.file.Path.of(dir), a.name());
            return best == null ? null : best.getFileName().toString();
        } catch (Exception ignored) {
            return null;
        }
    }

    /** File name of {@code path} when it is a program a student would run (not an installer, updater or crash tool). */
    static String programName(String path) {
        java.nio.file.Path p = safePath(path);
        if (p == null || p.getFileName() == null) return null;
        String fn = p.getFileName().toString();
        String low = fn.toLowerCase(Locale.ROOT);
        if (!low.endsWith(".exe") || notAProgram(low)) return null;
        String full = p.toString().toLowerCase(Locale.ROOT);
        if (isInstallerCache(full)) return null; // installer copies
        if (full.matches("[a-z]:\\\\windows\\\\.*")) return null; // cmd.exe, powershell.exe etc. say nothing about the app
        return fn;
    }

    static boolean isInstallerCache(String path) {
        String l = path.toLowerCase(Locale.ROOT);
        return l.contains("\\package cache\\") || l.contains("\\windows\\installer") || l.contains("\\downloaded installations\\");
    }

    private static final String[] OFFICE_APPS = {"WINWORD.EXE", "EXCEL.EXE", "POWERPNT.EXE", "ONENOTE.EXE", "OUTLOOK.EXE", "MSACCESS.EXE", "MSPUB.EXE"};

    /**
     * Suites that are one registry entry but several programs (Microsoft Office: Word, Excel, PowerPoint, ...).
     * The first is the main one; the console allows all of them together. Empty for ordinary apps.
     */
    static List<String> suiteExes(App a) {
        String n = a.name().toLowerCase(Locale.ROOT);
        boolean office = n.matches(".*(microsoft office|microsoft 365|office 365).*");
        boolean visio = n.contains("visio"), project = n.matches(".*microsoft project.*");
        if (!office && !visio && !project) return List.of();
        List<String> want = office ? List.of(OFFICE_APPS) : List.of(visio ? "VISIO.EXE" : "WINPROJ.EXE");
        List<String> found = new ArrayList<>();
        for (String pf : new String[]{System.getenv("ProgramFiles"), System.getenv("ProgramFiles(x86)")}) {
            if (pf == null) continue;
            for (String sub : new String[]{"Microsoft Office\\root\\Office16", "Microsoft Office\\Office16", "Microsoft Office\\root\\Office15"}) {
                java.nio.file.Path dir = java.nio.file.Path.of(pf, sub);
                if (!java.nio.file.Files.isDirectory(dir)) continue;
                for (String e : want) if (java.nio.file.Files.isRegularFile(dir.resolve(e)) && !found.contains(e)) found.add(e);
            }
        }
        return found;
    }

    private static boolean notAProgram(String lowFileName) {
        return lowFileName.matches(".*(unins|setup|install|update|updater|crash|report|helper|elevat|redist|vc_redist|dotnet-|"
                + "squirrel|notification_helper|launcher_old|bugreport|diagnos|repair|createdump|wermgr|service|svc|"
                + "clicktorun|telemetry|broker|watchdog).*");
    }

    /** The main program of a Store (MSIX) app: the Executable its manifest names for the Start-menu entry. */
    static String storeExe(App a) {
        try {
            String loc = a.installLocation();
            if (loc == null || loc.isBlank()) return null;
            String xml = java.nio.file.Files.readString(java.nio.file.Path.of(loc, "AppxManifest.xml"));
            String appId = a.appId() != null && a.appId().contains("!") ? a.appId().substring(a.appId().indexOf('!') + 1) : null;
            java.util.regex.Matcher m = java.util.regex.Pattern.compile("<Application\\b([^>]*)>").matcher(xml);
            String first = null;
            while (m.find()) {
                String attrs = m.group(1);
                java.util.regex.Matcher ex = java.util.regex.Pattern.compile("\\bExecutable=\"([^\"]+)\"").matcher(attrs);
                if (!ex.find()) continue;
                String exe = ex.group(1).replace('/', '\\');
                java.util.regex.Matcher id = java.util.regex.Pattern.compile("\\bId=\"([^\"]+)\"").matcher(attrs);
                if (appId != null && id.find() && id.group(1).equalsIgnoreCase(appId)) return fileName(exe);
                if (first == null) first = exe;
            }
            return first == null ? null : fileName(first);
        } catch (Exception e) {
            return null;
        }
    }

    private static String fileName(String path) {
        int i = Math.max(path.lastIndexOf('\\'), path.lastIndexOf('/'));
        return i >= 0 ? path.substring(i + 1) : path;
    }

    /**
     * The most likely program in an app folder, up to 4 levels deep: a name like the app's wins (MSBuild.exe for
     * "Build Tools", notepad++.exe for "Notepad++"), then programs in the folder itself or a bin folder, then size.
     */
    static java.nio.file.Path bestExeIn(java.nio.file.Path base, String appName) {
        if (base == null || !java.nio.file.Files.isDirectory(base)) return null;
        String low = base.toString().toLowerCase(Locale.ROOT);
        if (low.matches("[a-z]:\\\\(windows|program files|program files \\(x86\\)|programdata)?\\\\?")) return null; // too broad
        if (isInstallerCache(low) || low.matches(".*\\\\(microsoft|common files|microsoft shared|windowsapps)\\\\?")) return null;
        String want = appName.toLowerCase(Locale.ROOT).replaceAll("\\(.*?\\)", " ").replaceAll("[^a-z0-9+ ]", " ").trim();
        String wantJoined = want.replaceAll("[^a-z0-9+]", "");
        List<String> words = new ArrayList<>();
        for (String w : want.split("\\s+")) if (w.length() >= 3 && !w.matches("\\d.*|x64|x86|edition|microsoft|the|for|and|tools?|preview")) words.add(w);
        java.nio.file.Path best = null;
        long bestScore = Long.MIN_VALUE;
        int[] seen = {0};
        try (var w = java.nio.file.Files.walk(base, 4)) {
            var it = w.iterator();
            while (it.hasNext() && seen[0] < 4000) {
                java.nio.file.Path p = it.next();
                seen[0]++;
                String fn = p.getFileName() == null ? "" : p.getFileName().toString().toLowerCase(Locale.ROOT);
                if (!fn.endsWith(".exe") || notAProgram(fn)) continue;
                String stem = fn.substring(0, fn.length() - 4);
                String stemJ = stem.replaceAll("[^a-z0-9+]", "");
                int depth = base.relativize(p).getNameCount() - 1;
                String parent = p.getParent() == null ? "" : p.getParent().getFileName().toString().toLowerCase(Locale.ROOT);
                long score = 0;
                if (!stemJ.isEmpty() && (stemJ.equals(wantJoined) || wantJoined.startsWith(stemJ) && stemJ.length() >= 3
                        || stemJ.startsWith(wantJoined) && wantJoined.length() >= 3)) score += 1L << 44;
                for (String wd : words) if (stem.contains(wd)) score += 1L << 42;
                if (depth == 0) score += 1L << 41;
                else if (parent.equals("bin") || parent.equals("app")) score += 1L << 40;
                score -= (long) depth << 36;
                try { score += Math.min(java.nio.file.Files.size(p), 1L << 35); } catch (Exception ignored) { }
                if (score > bestScore) { bestScore = score; best = p; }
            }
        } catch (Exception ignored) { }
        return best;
    }

    /** Runtimes, drivers, SDKs and updates: installed software with no program of its own to allow. */
    static boolean noProgram(App a) {
        String n = a.name().toLowerCase(Locale.ROOT);
        return n.matches(".*(redistributable|runtime|visual studio installer|\\bsdk\\b|software development kit|driver|update health|hotfix|"
                + "language pack|compatibility fix|addon|add-on|corefonts|editorfonts|vs_|webview2|\\bframework\\b|"
                + "visual c\\+\\+|\\.net (desktop )?runtime|windows app runtime).*");
    }

    /** Lower-case letters and digits of a name without "(x64)"-style notes and trailing version numbers. */
    static String normName(String name) {
        StringBuilder keep = new StringBuilder();
        String[] words = name.toLowerCase(Locale.ROOT).replaceAll("\\(.*?\\)", " ").trim().split("\\s+");
        for (int i = 0; i < words.length; i++) {
            if (i > 0 && words[i].matches("v?\\d+([._-]\\d+)*")) break;
            keep.append(words[i]);
        }
        return keep.toString().replaceAll("[^a-z0-9+]", "");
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
