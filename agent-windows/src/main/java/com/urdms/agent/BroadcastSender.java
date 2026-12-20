package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.java_websocket.client.WebSocketClient;
import org.java_websocket.handshake.ServerHandshake;

import javax.imageio.IIOImage;
import javax.imageio.ImageIO;
import javax.imageio.ImageWriteParam;
import javax.imageio.ImageWriter;
import javax.imageio.stream.MemoryCacheImageOutputStream;
import java.awt.*;
import java.awt.image.BufferedImage;
import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.InputStreamReader;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * The admin side of a screen broadcast, run by the console app:
 * {@code java -jar urdms-agent.jar --broadcast-send SERVER_URL BROADCAST_ID [--fps N] [--width PX] [--quality Q]
 * [--source monitor:I|window:HWND]} with the broadcast key as the first line on stdin (keys stay out of the process
 * list). Later stdin lines: {@code stop}, or {@code source monitor:I|window:HWND} to switch what is shown.
 * {@code --list-sources} prints the monitors and windows that can be shared as one JSON line.
 *
 * <p>Captures one monitor with AWT Robot, draws the mouse pointer, scales it down, and uploads it as JPEG over
 * one WebSocket; the server copies each frame to every lab PC. Unchanged screens are not re-sent (a still slide
 * costs nothing after the first frame), and a frame is skipped while the previous one is still being uploaded,
 * so a slow uplink lowers the frame rate instead of building up delay. Prints one JSON line per event/2 s of
 * stats on stdout. Ends when stdin closes or says "stop", or when the server ends the broadcast.
 */
public final class BroadcastSender {
    private static final ObjectMapper JSON = new ObjectMapper();

    private BroadcastSender() {}

    /** {@code --list-sources}: one JSON line with monitors and windows, for the console's picker. */
    public static void listSources() {
        emit(ShareSources.list());
    }

    public static void main(String[] args) {
        try {
            run(args);
        } catch (Throwable t) {
            emit(Map.of("event", "error", "message", "Screen capture failed: " + t));
            System.exit(3);
        }
    }

    private static void run(String[] args) throws Exception {
        String server = args[1].replaceAll("/+$", "");
        String id = args[2];
        double fps = 3;
        // 1366 px at quality 0.5 is ~50-70 KB per changed frame: ~1.5 Mbit/s at 3 frames/s on a busy screen,
        // nothing on a still one. A slower uplink lowers the frame rate by itself (busy frames are skipped).
        int width = 1366;
        ShareSources.Source source = new ShareSources.Source("monitor", -1);
        float quality = 0.5f;
        for (int i = 3; i + 1 < args.length; i++) {
            switch (args[i]) {
                case "--fps" -> fps = Math.max(0.2, Math.min(15, Double.parseDouble(args[++i])));
                case "--width" -> width = Math.max(320, Math.min(3840, Integer.parseInt(args[++i])));
                case "--quality" -> quality = (float) Math.max(0.2, Math.min(0.95, Double.parseDouble(args[++i])));
                case "--monitor" -> source = new ShareSources.Source("monitor", Integer.parseInt(args[++i]));
                case "--source" -> source = ShareSources.Source.parse(args[++i]);
                default -> { }
            }
        }
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
        String key = in.readLine();
        if (key == null || key.isBlank()) { emit(Map.of("event", "error", "message", "no broadcast key on stdin")); System.exit(2); }
        new BroadcastSender.Run(server, id, key.trim(), fps, width, quality, source, in).run();
    }

    /** UTF-8 whatever the console code page is: the console decodes these lines as UTF-8 (window titles). */
    private static final java.io.PrintStream OUT =
            new java.io.PrintStream(new java.io.FileOutputStream(java.io.FileDescriptor.out), true, StandardCharsets.UTF_8);

    static synchronized void emit(Map<String, ?> m) {
        try { OUT.println(JSON.writeValueAsString(m)); OUT.flush(); } catch (Exception ignored) { }
    }

    static final class Run {
        final String url;
        final long periodMs;
        final int width;
        final float quality;
        volatile ShareSources.Source source;
        final BufferedReader stdin;
        volatile boolean done;
        volatile WebSocketClient ws;
        volatile JsonNode serverStats;
        int seq;
        long sentFrames, sentBytes, skippedSame, skippedBusy, windowFrames, windowBytes, windowFrom = System.currentTimeMillis();

        Run(String server, String id, String key, double fps, int width, float quality, ShareSources.Source source, BufferedReader stdin) {
            String wsb = server.startsWith("https://") ? "wss://" + server.substring(8)
                    : server.startsWith("http://") ? "ws://" + server.substring(7) : "ws://" + server;
            this.url = wsb + "/ws/broadcast?id=" + URLEncoder.encode(id, StandardCharsets.UTF_8)
                    + "&key=" + URLEncoder.encode(key, StandardCharsets.UTF_8);
            this.periodMs = Math.round(1000 / fps);
            this.width = width; this.quality = quality; this.source = source; this.stdin = stdin;
        }

        void run() throws Exception {
            Thread watch = new Thread(() -> {
                try {
                    String l;
                    while ((l = stdin.readLine()) != null) {
                        String t = l.trim();
                        if (t.equalsIgnoreCase("stop")) break;
                        if (t.toLowerCase().startsWith("source ")) {
                            source = ShareSources.Source.parse(t.substring(7));
                            emit(Map.of("event", "source", "source", source.toString()));
                        }
                    }
                } catch (Exception ignored) { }
                finish("stopped");
            }, "stdin-watch");
            watch.setDaemon(true);
            watch.start();

            connect();
            Robot robot = new Robot();
            emit(Map.of("event", "source", "source", source.toString()));
            String lastWarn = null;
            long[] lastSig = null;
            long lastSentAt = 0, nextAt = System.currentTimeMillis();
            ImageWriter writer = ImageIO.getImageWritersByFormatName("jpeg").next();
            ImageWriteParam p = writer.getDefaultWriteParam();
            p.setCompressionMode(ImageWriteParam.MODE_EXPLICIT);
            p.setCompressionQuality(quality);
            while (!done) {
                long now = System.currentTimeMillis();
                if (now < nextAt) { Thread.sleep(nextAt - now); continue; }
                nextAt = now + periodMs;
                WebSocketClient c = ws;
                if (c == null || !c.isOpen()) { stats(); continue; }
                if (c.hasBufferedData()) { skippedBusy++; stats(); continue; } // uplink still busy: skip, don't queue
                long captured = System.currentTimeMillis();
                ShareSources.Source src = source;
                BufferedImage full;
                String warn = null;
                if (src.isWindow()) {
                    if (!ShareSources.exists(src.value())) {
                        // The shared window was closed: fall back to the main screen rather than freezing.
                        source = new ShareSources.Source("monitor", -1);
                        emit(Map.of("event", "source", "source", source.toString(), "reason", "The shared window was closed; showing your screen"));
                        continue;
                    }
                    full = ShareSources.iconic(src.value()) ? null : ShareSources.captureWindow(src.value());
                    if (full == null) {
                        warn = ShareSources.iconic(src.value()) ? "The shared window is minimized; students see the last picture"
                                : "The shared window cannot be captured right now";
                    } else {
                        Rectangle b = ShareSources.bounds(src.value());
                        Point cur = ShareSources.cursorPhysical();
                        if (b != null && cur != null) drawPointer(full, b, cur);
                    }
                } else {
                    Rectangle area = monitorArea((int) src.value());
                    full = robot.createScreenCapture(area);
                    PointerInfo pi = MouseInfo.getPointerInfo();
                    if (pi != null) drawPointer(full, area, pi.getLocation());
                }
                if (!java.util.Objects.equals(warn, lastWarn)) {
                    lastWarn = warn;
                    emit(warn == null ? Map.of("event", "warn_clear") : Map.of("event", "warn", "message", warn));
                }
                if (full == null) { stats(); continue; }
                int w = Math.min(width, full.getWidth());
                int h = Math.max(1, (int) Math.round(full.getHeight() * (w / (double) full.getWidth())));
                BufferedImage img = new BufferedImage(w, h, BufferedImage.TYPE_INT_RGB);
                Graphics2D g = img.createGraphics();
                g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR);
                g.setRenderingHint(RenderingHints.KEY_RENDERING, RenderingHints.VALUE_RENDER_QUALITY);
                g.drawImage(full, 0, 0, w, h, null);
                g.dispose();
                long[] sig = signature(img);
                if (lastSig != null && java.util.Arrays.equals(sig, lastSig) && captured - lastSentAt < 10_000) {
                    skippedSame++;
                    stats();
                    continue;
                }
                ByteArrayOutputStream bos = new ByteArrayOutputStream(128 * 1024);
                bos.write(new byte[16]);
                try (MemoryCacheImageOutputStream ios = new MemoryCacheImageOutputStream(bos)) {
                    writer.setOutput(ios);
                    writer.write(null, new IIOImage(img, null, null), p);
                }
                byte[] f = bos.toByteArray();
                ByteBuffer hb = ByteBuffer.wrap(f, 0, 16);
                hb.put((byte) 'U').put((byte) 'B').put((byte) 1).put((byte) 0).putInt(++seq).putLong(captured);
                try {
                    c.send(f);
                    lastSig = sig;
                    lastSentAt = captured;
                    sentFrames++; sentBytes += f.length; windowFrames++; windowBytes += f.length;
                } catch (Exception e) {
                    emit(Map.of("event", "warn", "message", String.valueOf(e.getMessage())));
                }
                stats();
            }
            writer.dispose();
            System.exit(0);
        }

        /** Cheap change detector: every 8th pixel on every 8th row, summed per band (catches text, cursor moves). */
        static long[] signature(BufferedImage img) {
            int bands = 32;
            long[] s = new long[bands];
            int h = img.getHeight(), w = img.getWidth();
            for (int y = 0; y < h; y += 4) {
                int band = y * bands / h;
                long acc = s[band];
                for (int x = (y / 4) % 4; x < w; x += 4) acc = acc * 31 + img.getRGB(x, y);
                s[band] = acc;
            }
            return s;
        }

        static Rectangle monitorArea(int index) {
            GraphicsEnvironment ge = GraphicsEnvironment.getLocalGraphicsEnvironment();
            GraphicsDevice[] screens = ge.getScreenDevices();
            GraphicsDevice dev = index >= 0 && index < screens.length ? screens[index] : ge.getDefaultScreenDevice();
            return dev.getDefaultConfiguration().getBounds();
        }

        /** Draws an arrow at {@code m} (same coordinate space as {@code area}) when it is inside the area. */
        static void drawPointer(BufferedImage img, Rectangle area, Point m) {
            try {
                if (m == null || !area.contains(m)) return;
                double sx = img.getWidth() / (double) area.width, sy = img.getHeight() / (double) area.height;
                int x = (int) ((m.x - area.x) * sx), y = (int) ((m.y - area.y) * sy);
                double k = Math.max(1, img.getWidth() / 1280.0);
                Polygon arrow = new Polygon();
                int[][] pts = {{0, 0}, {0, 17}, {4, 13}, {7, 20}, {10, 19}, {7, 12}, {12, 12}};
                for (int[] q : pts) arrow.addPoint(x + (int) (q[0] * k), y + (int) (q[1] * k));
                Graphics2D g = img.createGraphics();
                g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
                g.setColor(Color.WHITE);
                g.fillPolygon(arrow);
                g.setColor(Color.BLACK);
                g.setStroke(new BasicStroke((float) k));
                g.drawPolygon(arrow);
                g.dispose();
            } catch (Exception ignored) { }
        }

        void stats() {
            long now = System.currentTimeMillis();
            if (now - windowFrom < 2000) return;
            double secs = (now - windowFrom) / 1000.0;
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("event", "stats");
            m.put("fps", Math.round(windowFrames / secs * 10) / 10.0);
            m.put("kbps", Math.round(windowBytes * 8 / secs / 1000));
            m.put("avgKB", windowFrames == 0 ? 0 : windowBytes / windowFrames / 1024);
            m.put("frames", sentFrames);
            m.put("unchanged", skippedSame);
            m.put("busy", skippedBusy);
            WebSocketClient c = ws;
            m.put("connected", c != null && c.isOpen());
            JsonNode st = serverStats;
            if (st != null) { m.put("viewers", st.path("viewers").asInt()); m.put("agents", st.path("agents").asInt()); }
            emit(m);
            windowFrames = 0; windowBytes = 0; windowFrom = now;
        }

        void connect() {
            if (done) return;
            try {
                WebSocketClient c = new WebSocketClient(new URI(url), new org.java_websocket.drafts.Draft_6455(), null, 15_000) {
                    @Override public void onOpen(ServerHandshake h) { emit(Map.of("event", "connected")); }
                    @Override public void onMessage(String message) {
                        try {
                            JsonNode n = JSON.readTree(message);
                            if ("stats".equals(n.path("type").asText())) serverStats = n;
                        } catch (Exception ignored) { }
                    }
                    @Override public void onClose(int code, String reason, boolean remote) {
                        if (done) return;
                        if (code == 4000 || code == 4004 || code == 1008 || code == 4001) {
                            finish(reason == null || reason.isBlank() ? "ended" : reason);
                            return;
                        }
                        emit(Map.of("event", "reconnecting", "code", code));
                        Thread t = new Thread(() -> {
                            try { Thread.sleep(2000); } catch (InterruptedException ignored) { }
                            connect();
                        }, "bcast-reconnect");
                        t.setDaemon(true);
                        t.start();
                    }
                    @Override public void onError(Exception ex) { emit(Map.of("event", "warn", "message", String.valueOf(ex.getMessage()))); }
                };
                c.setConnectionLostTimeout(30);
                c.setTcpNoDelay(true);
                ws = c;
                c.connect();
            } catch (Exception e) {
                emit(Map.of("event", "error", "message", String.valueOf(e.getMessage())));
            }
        }

        void finish(String why) {
            if (done) return;
            done = true;
            emit(Map.of("event", "ended", "reason", why));
            WebSocketClient c = ws;
            if (c != null) try { c.close(); } catch (Exception ignored) { }
        }
    }
}
