package com.urdms.agent;

import javax.swing.*;
import java.awt.*;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Always-on-top banner shown while anyone is viewing or controlling this PC.
 * This is a deliberate transparency feature and cannot be disabled from the server.
 */
public final class SessionBanner {
    private static final Map<String, String> ACTIVE = new ConcurrentHashMap<>();
    private static JWindow window;
    private static JLabel label;

    private SessionBanner() {}

    public static void add(String sessionId, String text) {
        ACTIVE.put(sessionId, text);
        refresh();
    }

    public static void remove(String sessionId) {
        ACTIVE.remove(sessionId);
        refresh();
    }

    private static void refresh() {
        SwingUtilities.invokeLater(() -> {
            if (ACTIVE.isEmpty()) {
                if (window != null) window.setVisible(false);
                return;
            }
            if (window == null) {
                window = new JWindow();
                window.setAlwaysOnTop(true);
                window.setFocusableWindowState(false);
                label = new JLabel("", SwingConstants.CENTER);
                label.setOpaque(true);
                label.setBackground(new Color(200, 30, 30));
                label.setForeground(Color.WHITE);
                label.setFont(label.getFont().deriveFont(Font.BOLD, 13f));
                label.setBorder(BorderFactory.createEmptyBorder(4, 14, 4, 14));
                window.add(label);
            }
            label.setText("●  " + String.join("   |   ", ACTIVE.values()));
            window.pack();
            Rectangle screen = GraphicsEnvironment.getLocalGraphicsEnvironment().getDefaultScreenDevice()
                    .getDefaultConfiguration().getBounds();
            window.setLocation(screen.x + (screen.width - window.getWidth()) / 2, screen.y);
            window.setVisible(true);
        });
    }
}
