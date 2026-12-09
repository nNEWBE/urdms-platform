package com.urdms.agent;

import javax.swing.*;
import java.awt.*;
import java.awt.event.WindowAdapter;
import java.awt.event.WindowEvent;
import java.util.function.Consumer;

/**
 * The PC user's side of a voice call: a small always-on-top window that asks before this PC's
 * microphone is turned on, and stays up while the call lasts so the mic can be switched off (or
 * back on) at any time. The remote person is heard through the speakers either way - the session
 * banner says so - but nobody can hear this PC unless someone at it clicks "Allow".
 */
final class VoicePanel {
    private final String viewer;
    private final Consumer<Boolean> onMicChoice;
    private JDialog dialog;
    private JLabel text;
    private JButton primary;
    private JButton secondary;

    /** @param onMicChoice called on the Swing thread with true (mic on) or false (mic off) */
    VoicePanel(String viewer, Consumer<Boolean> onMicChoice) {
        this.viewer = viewer;
        this.onMicChoice = onMicChoice;
    }

    /** First prompt when the call starts. */
    void ask() {
        SwingUtilities.invokeLater(() -> {
            ensure();
            show("<b>" + esc(viewer) + "</b> started a voice call.<br>You can hear them through this PC's speakers."
                            + "<br><br>Let them hear you?",
                    "Allow microphone", true, "Keep my mic off", false);
        });
    }

    void showMicOn() {
        SwingUtilities.invokeLater(() -> {
            ensure();
            show("Voice call with <b>" + esc(viewer) + "</b>.<br><b>Your microphone is on</b> - they can hear you.",
                    "Turn my mic off", false, null, false);
        });
    }

    void showMicOff() {
        SwingUtilities.invokeLater(() -> {
            ensure();
            show("Voice call with <b>" + esc(viewer) + "</b>.<br>Your microphone is off - they cannot hear you.",
                    "Turn my mic on", true, null, false);
        });
    }

    void close() {
        SwingUtilities.invokeLater(() -> {
            if (dialog != null) dialog.dispose();
            dialog = null;
        });
    }

    private void show(String html, String primaryLabel, boolean primaryMic, String secondaryLabel, boolean secondaryMic) {
        text.setText("<html><div style='width:260px'>" + html + "</div></html>");
        rewire(primary, primaryLabel, primaryMic);
        rewire(secondary, secondaryLabel, secondaryMic);
        dialog.pack();
        Rectangle screen = GraphicsEnvironment.getLocalGraphicsEnvironment().getMaximumWindowBounds();
        dialog.setLocation(screen.x + screen.width - dialog.getWidth() - 16, screen.y + screen.height - dialog.getHeight() - 16);
        dialog.setVisible(true);
        dialog.toFront();
    }

    private void rewire(JButton b, String label, boolean mic) {
        for (var l : b.getActionListeners()) b.removeActionListener(l);
        b.setVisible(label != null);
        if (label == null) return;
        b.setText(label);
        b.addActionListener(e -> onMicChoice.accept(mic));
    }

    private void ensure() {
        if (dialog != null) return;
        dialog = new JDialog((Frame) null, "URDMS voice call");
        dialog.setAlwaysOnTop(true);
        dialog.setResizable(false);
        dialog.setDefaultCloseOperation(WindowConstants.DO_NOTHING_ON_CLOSE);
        // Closing the window is a "no": the call continues, the microphone stays (or goes) off.
        dialog.addWindowListener(new WindowAdapter() {
            @Override public void windowClosing(WindowEvent e) { onMicChoice.accept(false); }
        });
        text = new JLabel();
        text.setBorder(BorderFactory.createEmptyBorder(14, 16, 10, 16));
        primary = new JButton();
        secondary = new JButton();
        JPanel buttons = new JPanel(new FlowLayout(FlowLayout.RIGHT, 8, 10));
        buttons.add(secondary);
        buttons.add(primary);
        JPanel root = new JPanel(new BorderLayout());
        root.add(text, BorderLayout.CENTER);
        root.add(buttons, BorderLayout.SOUTH);
        dialog.setContentPane(root);
    }

    private static String esc(String s) {
        return s == null ? "" : s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
    }
}
