package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import javax.imageio.ImageIO;
import javax.swing.Icon;
import javax.swing.filechooser.FileSystemView;
import java.awt.*;
import java.awt.image.BufferedImage;
import java.io.ByteArrayOutputStream;
import java.io.File;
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

/**
 * Real application icons for the console. The icon of an app's DisplayIcon (or its exe) is rendered to a
 * small PNG, cached on disk here, and uploaded once to the server (which shares it with every console and PC).
 */
public final class AppIcons {
    private AppIcons() {}

    private static final ObjectMapper JSON = new ObjectMapper();
    private static final HttpClient HTTP = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(10)).build();
    private static final int SIZE = 32;

    /** Cache key: stable for the same icon source, so PCs with the same app share one server-side PNG. */
    public static String keyFor(InstalledApps.App a) {
        String src = source(a);
        if (src == null) return null;
        return sha1(src.toLowerCase(Locale.ROOT)).substring(0, 20);
    }

    private static String source(InstalledApps.App a) {
        String f = InstalledApps.iconFile(a);
        if (f != null && Files.isRegularFile(Path.of(f))) return f;
        String t = InstalledApps.launchTarget(a);
        if (t != null && t.toLowerCase(Locale.ROOT).endsWith(".exe")) return t;
        return null;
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

    /** PNG bytes for an app (cached), or null when no icon can be read. */
    static byte[] png(InstalledApps.App a) {
        String key = keyFor(a);
        String src = source(a);
        if (key == null || src == null) return null;
        Path cached = cacheDir().resolve(key + ".png");
        try {
            if (Files.isRegularFile(cached)) return Files.readAllBytes(cached);
            Icon icon = FileSystemView.getFileSystemView().getSystemIcon(new File(src), SIZE, SIZE);
            if (icon == null) return null;
            int w = Math.max(icon.getIconWidth(), 1), h = Math.max(icon.getIconHeight(), 1);
            BufferedImage img = new BufferedImage(SIZE, SIZE, BufferedImage.TYPE_INT_ARGB);
            Graphics2D g = img.createGraphics();
            g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC);
            g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
            BufferedImage raw = new BufferedImage(w, h, BufferedImage.TYPE_INT_ARGB);
            Graphics2D rg = raw.createGraphics();
            icon.paintIcon(null, rg, 0, 0);
            rg.dispose();
            g.drawImage(raw, 0, 0, SIZE, SIZE, null);
            g.dispose();
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            ImageIO.write(img, "png", out);
            byte[] b = out.toByteArray();
            Files.write(cached, b);
            return b;
        } catch (Throwable t) {
            return null;
        }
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
            String k = keyFor(a);
            if (k != null) byKey.putIfAbsent(k, a);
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
        Map<String, String> batch = new LinkedHashMap<>();
        for (JsonNode k : missing) {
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
