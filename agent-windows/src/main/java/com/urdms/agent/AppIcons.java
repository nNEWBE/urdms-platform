package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import javax.imageio.ImageIO;
import java.awt.*;
import java.awt.image.BufferedImage;
import java.io.ByteArrayOutputStream;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.time.Duration;
import java.util.*;
import java.util.List;

/**
 * Real application icons for the console. The icon of an app's DisplayIcon (or its exe) is rendered to a
 * small PNG, cached on disk here, and uploaded once to the server (which shares it with every console and PC).
 */
public final class AppIcons {
    private AppIcons() {}

    private static final ObjectMapper JSON = new ObjectMapper();
    private static final HttpClient HTTP = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(10)).build();
    private static final int SIZE = 32;

    /** One place an icon can be read from: a file plus the icon index inside it (exe / dll / ico), or an image file. */
    record Src(String path, int index) {}

    /** Cache key: stable for the same icon source, so PCs with the same app share one server-side PNG. */
    public static String keyFor(InstalledApps.App a) {
        return KEYS.computeIfAbsent(a.key() + "|" + a.name() + "|" + a.version(), k -> computeKey(a));
    }

    private static final java.util.concurrent.ConcurrentHashMap<String, String> KEYS = new java.util.concurrent.ConcurrentHashMap<>();

    private static String computeKey(InstalledApps.App a) {
        List<Src> c = candidates(a);
        String basis = c.isEmpty() ? "mono|" + a.name() : c.get(0).path() + "|" + c.get(0).index();
        // "v3" so icons saved by older agents (blank document icons, tiny upscaled ones) are replaced.
        return sha1(("v3|" + basis).toLowerCase(Locale.ROOT)).substring(0, 20);
    }

    /** Every file the app's icon could come from, best first. Only existing files are listed. */
    static List<Src> candidates(InstalledApps.App a) {
        List<Src> out = new ArrayList<>();
        String di = a.displayIcon();
        if (di != null && !di.isBlank()) {
            String s = di.trim();
            int idx = 0;
            int c = s.lastIndexOf(',');
            if (c > 2 && s.substring(c + 1).trim().matches("-?\\d+")) {
                idx = Integer.parseInt(s.substring(c + 1).trim());
                s = s.substring(0, c);
            }
            s = expand(s.replace("\"", "").trim());
            if (Files.isRegularFile(Path.of(safe(s)))) out.add(new Src(s, idx));
        }
        String t = InstalledApps.launchTarget(a);
        if (t != null && !t.startsWith("shell:") && Files.isRegularFile(Path.of(safe(t)))) out.add(new Src(t, 0));
        List<String> dirs = new ArrayList<>();
        if (a.installLocation() != null && !a.installLocation().isBlank()) dirs.add(a.installLocation());
        for (String u : new String[]{a.uninstallString(), a.quietUninstallString()}) {
            if (u == null) continue;
            java.util.regex.Matcher m = java.util.regex.Pattern.compile("(?i)^\\s*\"?([a-z]:\\\\[^\"]*?\\.exe)").matcher(u);
            if (m.find()) {
                Path parent = Path.of(safe(m.group(1))).getParent();
                String d = parent == null ? "" : parent.toString().toLowerCase(Locale.ROOT);
                if (parent != null && !d.startsWith("c:\\windows") && !d.endsWith("installer")) dirs.add(parent.toString());
            }
        }
        for (String loc : dirs) {
            try (var w = Files.walk(Path.of(safe(loc.replace("\"", ""))), 2)) {
                String want = a.name().toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]", "");
                w.filter(p -> p.toString().toLowerCase(Locale.ROOT).endsWith(".exe")).filter(Files::isRegularFile).sorted(Comparator.comparingLong((Path p) -> {
                    String stem = p.getFileName().toString().toLowerCase(Locale.ROOT).replaceAll("\\.exe$", "").replaceAll("[^a-z0-9]", "");
                    String fn = p.getFileName().toString().toLowerCase(Locale.ROOT);
                    long score = 0;
                    if (!stem.isEmpty() && (want.contains(stem) || stem.contains(want))) score += 1_000_000_000L;
                    if (fn.contains("unins") || fn.contains("setup") || fn.contains("update") || fn.contains("crash") || fn.contains("helper")) score -= 2_000_000_000L;
                    try { score += Files.size(p) / 1024; } catch (Exception ignored) { }
                    return -score;
                })).limit(3).forEach(p -> out.add(new Src(p.toString(), 0)));
            } catch (Exception ignored) { }
        }
        if (out.isEmpty()) out.addAll(startMenuShortcuts(a.name()));
        return out;
    }

    /** Start-menu shortcuts that belong to this app (by name or folder), for MSI apps that register no icon or folder. */
    static List<Src> startMenuShortcuts(String appName) {
        List<Src> out = new ArrayList<>();
        StringBuilder keep = new StringBuilder();
        String[] words = appName.replaceAll("\\(.*?\\)", " ").trim().split("\\s+");
        for (int i = 0; i < words.length; i++) {
            if (i > 0 && words[i].matches("v?\\d+([._-]\\d+)*")) break;
            keep.append(words[i]);
        }
        String want = keep.toString().toLowerCase(Locale.ROOT);
        if (want.length() < 4) return out;
        String pd = System.getenv("ProgramData"), ad = System.getenv("APPDATA");
        for (String root : new String[]{pd == null ? null : pd + "\\Microsoft\\Windows\\Start Menu\\Programs", ad == null ? null : ad + "\\Microsoft\\Windows\\Start Menu\\Programs"}) {
            if (root == null || !Files.isDirectory(Path.of(root))) continue;
            try (var w = Files.walk(Path.of(root), 4)) {
                w.filter(p -> p.toString().toLowerCase(Locale.ROOT).endsWith(".lnk"))
                        .filter(p -> !p.getFileName().toString().toLowerCase(Locale.ROOT).contains("uninstall"))
                        .filter(p -> p.toString().substring(root.length()).toLowerCase(Locale.ROOT).replace(" ", "").contains(want))
                        .limit(3).forEach(p -> out.add(new Src(p.toString(), 0)));
            } catch (Exception ignored) { }
        }
        return out;
    }

    private static String safe(String p) { try { return Path.of(p).toString(); } catch (Exception e) { return "NUL:"; } }

    private static String expand(String s) {
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("%([^%]+)%").matcher(s);
        StringBuilder sb = new StringBuilder();
        while (m.find()) {
            String v = System.getenv(m.group(1));
            m.appendReplacement(sb, java.util.regex.Matcher.quoteReplacement(v == null ? m.group() : v));
        }
        m.appendTail(sb);
        return sb.toString();
    }

    private static String sha1(String s) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-1").digest(s.getBytes(StandardCharsets.UTF_8)));
        } catch (Exception e) { throw new IllegalStateException(e); }
    }

    private static Path cacheDir() {
        Path d = AgentConfig.file().resolveSibling("icons");
        try { Files.createDirectories(d); } catch (Exception ignored) { }
        return d;
    }

    private static final String EXTRACT_PS = """
            $ErrorActionPreference = 'SilentlyContinue'
            Add-Type -AssemblyName System.Drawing
            Add-Type -TypeDefinition @"
            using System; using System.Runtime.InteropServices;
            public static class IcoX {
              [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern uint PrivateExtractIcons(string f, int i, int cx, int cy, IntPtr[] h, uint[] id, uint n, uint fl);
              [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);
            }
            "@
            function Load-Image($path, $idx, $depth) {
              $path = [Environment]::ExpandEnvironmentVariables($path)
              if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
              $ext = [IO.Path]::GetExtension($path).ToLower()
              if ($ext -in '.png','.jpg','.jpeg','.bmp','.gif') {
                $ms = New-Object IO.MemoryStream (,[IO.File]::ReadAllBytes($path))
                return New-Object Drawing.Bitmap ([Drawing.Image]::FromStream($ms))
              }
              if ($ext -eq '.lnk' -and $depth -lt 2) {
                $sc = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
                $loc = $sc.IconLocation
                if ($loc) {
                  $i = 0; $f = $loc; $c = $loc.LastIndexOf(',')
                  if ($c -gt 1) { $f = $loc.Substring(0, $c); [int]::TryParse($loc.Substring($c + 1), [ref]$i) | Out-Null }
                  $r = Load-Image $f $i ($depth + 1); if ($r) { return $r }
                }
                if ($sc.TargetPath) { return Load-Image $sc.TargetPath 0 ($depth + 1) }
                return $null
              }
              $h = New-Object IntPtr[] 1; $id = New-Object UInt32[] 1
              $n = [IcoX]::PrivateExtractIcons($path, $idx, 64, 64, $h, $id, 1, 0)
              if ($n -gt 0 -and $h[0] -ne [IntPtr]::Zero) {
                $ic = [Drawing.Icon]::FromHandle($h[0])
                $bmp = New-Object Drawing.Bitmap ($ic.ToBitmap())
                [IcoX]::DestroyIcon($h[0]) | Out-Null
                return $bmp
              }
              return $null
            }
            function Save-Png($bmp, $out) {
              $o = New-Object Drawing.Bitmap 64, 64, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
              $g = [Drawing.Graphics]::FromImage($o)
              $g.InterpolationMode = 'HighQualityBicubic'; $g.SmoothingMode = 'HighQuality'; $g.PixelOffsetMode = 'HighQuality'
              $g.Clear([Drawing.Color]::Transparent)
              $r = [Math]::Min(64.0 / $bmp.Width, 64.0 / $bmp.Height)
              $w = [int][Math]::Round($bmp.Width * $r); $hh = [int][Math]::Round($bmp.Height * $r)
              $g.DrawImage($bmp, [int][Math]::Floor((64 - $w) / 2), [int][Math]::Floor((64 - $hh) / 2), $w, $hh)
              $g.Dispose(); $o.Save($out, [Drawing.Imaging.ImageFormat]::Png); $o.Dispose()
            }
            foreach ($line in $input) {
              $p = $line.Split("`t")
              if ($p.Length -lt 3) { continue }
              for ($k = 2; $k -lt $p.Length; $k++) {
                $q = $p[$k].Split('|'); $idx = 0
                if ($q.Length -gt 1) { [int]::TryParse($q[$q.Length - 1], [ref]$idx) | Out-Null; $file = ($q[0..($q.Length - 2)] -join '|') } else { $file = $q[0] }
                try {
                  $bmp = Load-Image $file $idx 0
                  if ($bmp) { Save-Png $bmp $p[1]; $bmp.Dispose(); if (Test-Path -LiteralPath $p[1]) { Write-Output ('OK ' + $p[0]); break } }
                } catch { }
              }
            }
            """;

    /** Reads the real icons for these apps into the cache (one PowerShell run for all of them). */
    private static void extract(Map<String, InstalledApps.App> apps) {
        StringBuilder in = new StringBuilder();
        for (var e : apps.entrySet()) {
            Path out = cacheDir().resolve(e.getKey() + ".png");
            if (Files.isRegularFile(out)) continue;
            List<Src> c = candidates(e.getValue());
            if (c.isEmpty()) continue;
            in.append(e.getKey()).append('\t').append(out);
            for (Src s : c) in.append('\t').append(s.path()).append('|').append(s.index());
            in.append("\r\n");
        }
        if (in.length() == 0) return;
        try {
            Path script = cacheDir().resolve("extract.ps1");
            Files.writeString(script, EXTRACT_PS, StandardCharsets.UTF_8);
            Process p = new ProcessBuilder("powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script.toString())
                    .redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.DISCARD).start();
            try (var os = p.getOutputStream()) { os.write(in.toString().getBytes(StandardCharsets.UTF_8)); }
            if (!p.waitFor(180, java.util.concurrent.TimeUnit.SECONDS)) p.destroyForcibly();
        } catch (Exception e) {
            Log.warn("Icon extraction failed: " + e);
        }
    }

    /** PNG bytes for an app: its real icon, or (when the app ships none at all) a clean letter tile. */
    static byte[] png(InstalledApps.App a) {
        String key = keyFor(a);
        Path cached = cacheDir().resolve(key + ".png");
        try {
            if (!Files.isRegularFile(cached)) extract(Map.of(key, a));
            if (!Files.isRegularFile(cached)) Files.write(cached, monogram(a.name()));
            return Files.readAllBytes(cached);
        } catch (Throwable t) {
            return null;
        }
    }

    /** Last resort for apps with no icon anywhere: rounded tile in a colour taken from the name, with its first letter. */
    static byte[] monogram(String name) throws Exception {
        int S = 64;
        BufferedImage img = new BufferedImage(S, S, BufferedImage.TYPE_INT_ARGB);
        Graphics2D g = img.createGraphics();
        g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
        g.setRenderingHint(RenderingHints.KEY_TEXT_ANTIALIASING, RenderingHints.VALUE_TEXT_ANTIALIAS_ON);
        float hue = (Math.abs(name.toLowerCase(Locale.ROOT).hashCode()) % 360) / 360f;
        g.setPaint(new GradientPaint(0, 0, Color.getHSBColor(hue, 0.55f, 0.85f), S, S, Color.getHSBColor(hue, 0.7f, 0.62f)));
        g.fillRoundRect(2, 2, S - 4, S - 4, 18, 18);
        String letter = name.codePoints().filter(Character::isLetterOrDigit).limit(1).collect(StringBuilder::new, StringBuilder::appendCodePoint, StringBuilder::append).toString().toUpperCase(Locale.ROOT);
        if (letter.isEmpty()) letter = "?";
        g.setColor(Color.WHITE);
        g.setFont(new Font("Segoe UI", Font.BOLD, 34));
        FontMetrics fm = g.getFontMetrics();
        g.drawString(letter, (S - fm.stringWidth(letter)) / 2, (S - fm.getHeight()) / 2 + fm.getAscent());
        g.dispose();
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        ImageIO.write(img, "png", out);
        return out.toByteArray();
    }

    /**
     * Uploads icons the server does not have yet. Called in the background after the app list is built, so the
     * list itself is never delayed by icon extraction.
     */
    public static void syncAsync(AgentConfig cfg) {
        Thread t = new Thread(() -> {
            try { sync(cfg); } catch (Throwable e) { Log.warn("Icon sync failed: " + e.getMessage()); }
        }, "icon-sync");
        t.setDaemon(true);
        t.start();
    }

    static void sync(AgentConfig cfg) throws Exception {
        Map<String, InstalledApps.App> byKey = new LinkedHashMap<>();
        for (InstalledApps.App a : InstalledApps.scan()) {
            byKey.putIfAbsent(keyFor(a), a);
        }
        if (byKey.isEmpty()) return;
        String base = cfg.serverUrl.replaceAll("/+$", "") + "/api/agents/software/icons";
        String tok = "?token=" + URLEncoder.encode(cfg.token, StandardCharsets.UTF_8);
        HttpResponse<String> r = HTTP.send(HttpRequest.newBuilder(URI.create(base + "/check" + tok))
                .timeout(Duration.ofSeconds(20)).header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(JSON.writeValueAsString(Map.of("keys", byKey.keySet())))).build(),
                HttpResponse.BodyHandlers.ofString());
        if (r.statusCode() / 100 != 2) return;
        JsonNode missing = JSON.readTree(r.body()).path("missing");
        Map<String, InstalledApps.App> todo = new LinkedHashMap<>();
        for (JsonNode k : missing) if (byKey.containsKey(k.asText())) todo.put(k.asText(), byKey.get(k.asText()));
        extract(todo);
        Map<String, String> batch = new LinkedHashMap<>();
        for (JsonNode k : missing) {
            if (!byKey.containsKey(k.asText())) continue;
            byte[] png = png(byKey.get(k.asText()));
            if (png != null) batch.put(k.asText(), Base64.getEncoder().encodeToString(png));
            if (batch.size() >= 40) { post(base + tok, batch); batch.clear(); }
        }
        if (!batch.isEmpty()) post(base + tok, batch);
    }

    private static void post(String url, Map<String, String> icons) throws Exception {
        HTTP.send(HttpRequest.newBuilder(URI.create(url)).timeout(Duration.ofSeconds(30)).header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(JSON.writeValueAsString(Map.of("icons", icons)))).build(), HttpResponse.BodyHandlers.discarding());
    }
}
