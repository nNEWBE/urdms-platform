package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.java_websocket.client.WebSocketClient;
import org.java_websocket.handshake.ServerHandshake;

import javax.imageio.ImageIO;
import javax.swing.*;
import java.awt.*;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Shows the screen an admin is sharing (see the server's ScreenBroadcast). Frames come over their own
 * WebSocket ({@code /ws/broadcast}), so a big picture never delays commands on the main agent connection.
 * In "lock" mode the window covers the primary screen, stays on top and ignores close (Alt+F4); students
 * can still reach Ctrl+Alt+Del or the Windows key, but the window comes back to the front within a second.
 */
public final class BroadcastViewer {
    private static final ObjectMapper JSON = new ObjectMapper();
    private static BroadcastViewer active;

    private final AgentConfig cfg;
    private final String id, by;
    private final boolean lock;
    private volatile boolean stopped;
    private volatile WebSocketClient ws;
    private final AtomicReference<byte[]> latest = new AtomicReference<>();
    private final Object decodeSignal = new Object();
    private volatile BufferedImage image;
    private JFrame frame;
    private Timer frontTimer;
    // stats
    private long frames, latencySum, latencyN, statsFrom = System.currentTimeMillis(), totalFrames, lastLogAt;

    private BroadcastViewer(AgentConfig cfg, String id, String by, boolean lock) {
        this.cfg = cfg; this.id = id; this.by = by; this.lock = lock;
    }

    /** Server said a broadcast started (or still runs, after a reconnect). */
    public static synchronized void start(AgentConfig cfg, JsonNode m) {
        String id = m.path("id").asText();
        if (id.isEmpty()) return;
        if (GraphicsEnvironment.isHeadless()) { Log.warn("Screen broadcast ignored: no desktop"); return; }
        if (active != null && active.id.equals(id) && !active.stopped) return;
        if (active != null) active.stop();
        active = new BroadcastViewer(cfg, id, m.path("by").asText("Admin"), m.path("lock").asBoolean(true));
        active.begin();
    }

    public static synchronized void stop(String id) {
        if (active != null && (id == null || id.isEmpty() || active.id.equals(id))) { active.stop(); active = null; }
    }

    private void begin() {
        Log.info("Screen broadcast " + id + " from " + by + (lock ? " (locked full screen)" : " (window)"));
        SwingUtilities.invokeLater(this::showWindow);
        Thread dec = new Thread(this::decodeLoop, "broadcast-decode");
        dec.setDaemon(true);
        dec.start();
        connect();
    }

    private String url() {
        String base = cfg.serverUrl.replaceAll("/+$", "");
        String wsb = base.startsWith("https://") ? "wss://" + base.substring(8)
                : base.startsWith("http://") ? "ws://" + base.substring(7) : "ws://" + base;
        return wsb + "/ws/broadcast?device=" + URLEncoder.encode(cfg.token, StandardCharsets.UTF_8)
                + "&id=" + URLEncoder.encode(id, StandardCharsets.UTF_8);
    }

    private void connect() {
        if (stopped) return;
        try {
            WebSocketClient c = new WebSocketClient(new URI(url()), new org.java_websocket.drafts.Draft_6455(), null, 15_000) {
                @Override public void onOpen(ServerHandshake h) { Log.info("Screen broadcast connected"); }
                @Override public void onMessage(String message) { }
                @Override public void onMessage(ByteBuffer b) {
                    byte[] f = new byte[b.remaining()];
                    b.get(f);
                    latest.set(f);
                    synchronized (decodeSignal) { decodeSignal.notifyAll(); }
                }
                @Override public void onClose(int code, String reason, boolean remote) {
                    if (stopped) return;
                    if (code == 4000 || code == 4004 || code == 1008) { // ended, none running, or not for this PC
                        Log.info("Screen broadcast ended (" + reason + ")");
                        BroadcastViewer.stop(id);
                        return;
                    }
                    Thread t = new Thread(() -> {
                        try { Thread.sleep(2000); } catch (InterruptedException ignored) { }
                        connect();
                    }, "broadcast-reconnect");
                    t.setDaemon(true);
                    t.start();
                }
                @Override public void onError(Exception ex) { Log.warn("Screen broadcast: " + ex.getMessage()); }
            };
            c.setConnectionLostTimeout(30);
            ws = c;
            c.connect();
        } catch (Exception e) {
            Log.warn("Screen broadcast connect failed: " + e.getMessage());
        }
    }

    private void decodeLoop() {
        while (!stopped) {
            byte[] f = latest.getAndSet(null);
            if (f == null) {
                synchronized (decodeSignal) { try { decodeSignal.wait(1000); } catch (InterruptedException e) { return; } }
                continue;
            }
            if (f.length < 20 || f[0] != 'U' || f[1] != 'B') continue;
            long ts = ByteBuffer.wrap(f, 8, 8).getLong();
            try {
                BufferedImage img = ImageIO.read(new ByteArrayInputStream(f, 16, f.length - 16));
                if (img == null) continue;
                image = img;
                long lat = System.currentTimeMillis() - ts;
                frames++;
                totalFrames++;
                if (lat >= 0 && lat < 60_000) { latencySum += lat; latencyN++; }
                JFrame fr = frame;
                if (fr != null) fr.repaint();
            } catch (Exception e) {
                Log.warn("Bad broadcast frame: " + e.getMessage());
            }
            reportStats(false);
        }
    }

    private void reportStats(boolean force) {
        long now = System.currentTimeMillis();
        if (!force && now - statsFrom < 2000) return;
        double secs = Math.max(0.001, (now - statsFrom) / 1000.0);
        double fps = Math.round(frames / secs * 10) / 10.0;
        long lat = latencyN == 0 ? -1 : latencySum / latencyN;
        WebSocketClient c = ws;
        try {
            if (c != null && c.isOpen()) c.send(JSON.writeValueAsString(Map.of("type", "stats", "fps", fps,
                    "latencyMs", lat, "frames", totalFrames)));
        } catch (Exception ignored) { }
        if (force || now - lastLogAt >= 10_000) {
            lastLogAt = now;
            Log.info("Screen broadcast: " + fps + " fps, latency " + lat + " ms, " + totalFrames + " frames");
        }
        frames = 0; latencySum = 0; latencyN = 0; statsFrom = now;
    }

    // ------------------------------------------------------------------ window

    private void showWindow() {
        if (stopped) return;
        JFrame f = new JFrame("Shared screen - " + by);
        f.setDefaultCloseOperation(WindowConstants.DO_NOTHING_ON_CLOSE);
        if (!lock) {
            // The student closed the window: stop downloading pictures and tell the server (shown as "closed" to
            // the admin, who can reopen it with Retry). A hidden window that keeps streaming helps nobody.
            f.addWindowListener(new java.awt.event.WindowAdapter() {
                @Override public void windowClosing(java.awt.event.WindowEvent e) { closedByStudent(); }
            });
        }
        JComponent view = new JComponent() {
            @Override protected void paintComponent(Graphics g0) {
                Graphics2D g = (Graphics2D) g0;
                g.setColor(Color.BLACK);
                g.fillRect(0, 0, getWidth(), getHeight());
                g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR);
                g.setRenderingHint(RenderingHints.KEY_TEXT_ANTIALIASING, RenderingHints.VALUE_TEXT_ANTIALIAS_ON);
                BufferedImage img = image;
                if (img != null) {
                    double s = Math.min(getWidth() / (double) img.getWidth(), getHeight() / (double) img.getHeight());
                    int w = (int) (img.getWidth() * s), h = (int) (img.getHeight() * s);
                    g.drawImage(img, (getWidth() - w) / 2, (getHeight() - h) / 2, w, h, null);
                } else {
                    g.setColor(new Color(220, 220, 220));
                    g.setFont(g.getFont().deriveFont(Font.PLAIN, 22f));
                    String t = "Waiting for " + by + "'s screen...";
                    int tw = g.getFontMetrics().stringWidth(t);
                    g.drawString(t, (getWidth() - tw) / 2, getHeight() / 2);
                }
                if (lock) {
                    String t = by + " is sharing their screen";
                    g.setFont(g.getFont().deriveFont(Font.PLAIN, 13f));
                    int tw = g.getFontMetrics().stringWidth(t);
                    g.setColor(new Color(0, 0, 0, 150));
                    g.fillRoundRect(getWidth() - tw - 28, 8, tw + 20, 24, 12, 12);
                    g.setColor(Color.WHITE);
                    g.drawString(t, getWidth() - tw - 18, 25);
                }
            }
        };
        f.setContentPane(view);
        GraphicsConfiguration gc = GraphicsEnvironment.getLocalGraphicsEnvironment().getDefaultScreenDevice().getDefaultConfiguration();
        Rectangle b = gc.getBounds();
        if (lock) {
            f.setUndecorated(true);
            f.setAlwaysOnTop(true);
            f.setBounds(b);
            f.setType(Window.Type.NORMAL);
        } else {
            f.setSize((int) (b.width * 0.7), (int) (b.height * 0.7));
            f.setLocationRelativeTo(null);
        }
        f.setVisible(true);
        f.toFront();
        frame = f;
        if (lock) {
            frontTimer = new Timer(1000, e -> {
                if (frame == null) return;
                if (!frame.isActive() || frame.getExtendedState() == Frame.ICONIFIED) {
                    frame.setExtendedState(Frame.NORMAL);
                    frame.setAlwaysOnTop(true);
                    frame.toFront();
                }
            });
            frontTimer.start();
        }
    }

    private void closedByStudent() {
        synchronized (BroadcastViewer.class) {
            if (stopped) return;
            Log.info("Screen broadcast window closed by the user");
            closeCode = 4010;
            stop();
            if (active == this) active = null;
        }
    }

    private volatile int closeCode = 1000;

    private void stop() {
        if (stopped) return;
        stopped = true;
        reportStats(true);
        WebSocketClient c = ws;
        if (c != null) try { c.close(closeCode, closeCode == 4010 ? "closed by user" : "viewer closed"); } catch (Exception ignored) { }
        synchronized (decodeSignal) { decodeSignal.notifyAll(); }
        SwingUtilities.invokeLater(() -> {
            if (frontTimer != null) frontTimer.stop();
            if (frame != null) frame.dispose();
            frame = null;
        });
        Log.info("Screen broadcast " + id + " closed after " + totalFrames + " frames");
    }
}
