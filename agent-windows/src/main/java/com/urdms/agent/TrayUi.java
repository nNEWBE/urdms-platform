package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;

import javax.swing.*;
import javax.swing.table.DefaultTableModel;
import java.awt.*;
import java.awt.image.BufferedImage;
import java.util.Map;

/**
 * System-tray presence: always visible while the agent runs (transparency),
 * plus the student-facing "Request software" form and request history.
 */
public final class TrayUi {
    private final ServerConnection conn;
    private final AgentConfig cfg;
    private TrayIcon icon;
    private volatile JsonNode requests;
    private volatile String status = "Starting...";

    public TrayUi(ServerConnection conn, AgentConfig cfg) {
        this.conn = conn;
        this.cfg = cfg;
    }

    public void install() {
        if (!SystemTray.isSupported()) {
            Log.warn("System tray not supported; running without tray icon");
            return;
        }
        PopupMenu menu = new PopupMenu();
        MenuItem statusItem = new MenuItem("Status...");
        statusItem.addActionListener(e -> SwingUtilities.invokeLater(this::showStatus));
        MenuItem request = new MenuItem("Request software...");
        request.addActionListener(e -> SwingUtilities.invokeLater(this::showRequestForm));
        MenuItem history = new MenuItem("My requests...");
        history.addActionListener(e -> SwingUtilities.invokeLater(this::showRequests));
        menu.add(statusItem);
        menu.addSeparator();
        menu.add(request);
        menu.add(history);
        if (cfg.allowExit && !TamperGuard.isProtectedLocal()) {
            menu.addSeparator();
            MenuItem exit = new MenuItem("Exit agent");
            exit.addActionListener(e -> {
                if (TamperGuard.isProtectedLocal() || TamperGuard.isProtectedEffective(cfg)) {
                    JOptionPane.showMessageDialog(null,
                            "Closing URDMS Agent is blocked by lab tamper protection.",
                            "URDMS Agent", JOptionPane.WARNING_MESSAGE);
                    return;
                }
                System.exit(0);
            });
            menu.add(exit);
        }
        icon = new TrayIcon(makeIcon(new Color(120, 120, 120)), "URDMS Agent", menu);
        icon.setImageAutoSize(true);
        icon.addActionListener(e -> SwingUtilities.invokeLater(this::showStatus));
        try {
            SystemTray.getSystemTray().add(icon);
        } catch (AWTException e) {
            Log.error("Tray icon failed", e);
        }

        conn.onStatus(s -> {
            status = s;
            if (icon != null) {
                icon.setToolTip("URDMS Agent - " + s);
                icon.setImage(makeIcon(conn.isConnected() ? new Color(30, 160, 90) : new Color(200, 120, 30)));
            }
        });
        conn.onNotice(n -> {
            if (icon != null) icon.displayMessage("URDMS", n.path("message").asText(),
                    "error".equals(n.path("level").asText()) ? TrayIcon.MessageType.ERROR : TrayIcon.MessageType.INFO);
        });
        conn.onRequests(items -> requests = items);
    }

    private static Image makeIcon(Color c) {
        BufferedImage img = new BufferedImage(32, 32, BufferedImage.TYPE_INT_ARGB);
        Graphics2D g = img.createGraphics();
        g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
        g.setColor(c);
        g.fillRoundRect(2, 4, 28, 20, 6, 6);
        g.fillRect(12, 24, 8, 4);
        g.fillRect(8, 27, 16, 3);
        g.setColor(Color.WHITE);
        g.setFont(new Font("SansSerif", Font.BOLD, 13));
        g.drawString("U", 11, 19);
        g.dispose();
        return img;
    }

    private void showStatus() {
        JOptionPane.showMessageDialog(null,
                "<html><b>URDMS Lab Agent " + ServerConnection.VERSION + "</b><br><br>"
                        + "Computer: " + SystemInfo.hostname() + "<br>"
                        + "Device ID: " + cfg.deviceId + "<br>"
                        + "Server: " + cfg.serverUrl + "<br>"
                        + "Status: " + status + "<br><br>"
                        + "This PC is managed by the lab. A red banner appears at the top<br>"
                        + "of the screen whenever someone is viewing or controlling it.</html>",
                "URDMS Agent", JOptionPane.INFORMATION_MESSAGE);
    }

    private void showRequestForm() {
        JTextField student = new JTextField(20);
        JTextField software = new JTextField(20);
        JComboBox<String> type = new JComboBox<>(new String[]{
                "SOFTWARE_INSTALLATION", "IDE_INSTALLATION", "COMPILER_INSTALLATION", "SOFTWARE_UPDATE", "OTHER"});
        JTextArea reason = new JTextArea(4, 20);
        reason.setLineWrap(true);
        JPanel p = new JPanel(new GridBagLayout());
        GridBagConstraints c = new GridBagConstraints();
        c.fill = GridBagConstraints.HORIZONTAL;
        c.insets = new Insets(3, 3, 3, 3);
        Object[][] rows = {{"Student / User ID:", student}, {"Software name:", software}, {"Request type:", type},
                {"Reason:", new JScrollPane(reason)}, {"PC:", new JLabel(SystemInfo.hostname())}};
        for (int i = 0; i < rows.length; i++) {
            c.gridx = 0; c.gridy = i; c.weightx = 0;
            p.add(new JLabel((String) rows[i][0]), c);
            c.gridx = 1; c.weightx = 1;
            p.add((Component) rows[i][1], c);
        }
        while (true) {
            int r = JOptionPane.showConfirmDialog(null, p, "Request software from the lab admin",
                    JOptionPane.OK_CANCEL_OPTION, JOptionPane.PLAIN_MESSAGE);
            if (r != JOptionPane.OK_OPTION) return;
            String err = student.getText().isBlank() ? "Student ID is required"
                    : software.getText().isBlank() ? "Software name is required"
                    : reason.getText().isBlank() ? "Please give a reason" : null;
            if (err != null) { JOptionPane.showMessageDialog(null, err); continue; }
            if (!conn.isConnected()) {
                JOptionPane.showMessageDialog(null, "Not connected to the lab server. Try again later.",
                        "URDMS", JOptionPane.WARNING_MESSAGE);
                return;
            }
            conn.sendJson(Map.of("type", "software_request", "studentId", student.getText().trim(),
                    "software", software.getText().trim(), "requestType", type.getSelectedItem(),
                    "reason", reason.getText().trim()));
            return;
        }
    }

    private void showRequests() {
        DefaultTableModel model = new DefaultTableModel(new String[]{"#", "Software", "Type", "Status", "Admin reply", "Date"}, 0) {
            @Override public boolean isCellEditable(int r, int c) { return false; }
        };
        JsonNode items = requests;
        if (items != null) for (JsonNode r : items) {
            model.addRow(new Object[]{r.path("id").asLong(), r.path("software").asText(), r.path("requestType").asText(),
                    r.path("status").asText(), r.path("reply").asText(""), r.path("createdAt").asText().replace('T', ' ')});
        }
        JTable t = new JTable(model);
        t.setAutoCreateRowSorter(true);
        JScrollPane sp = new JScrollPane(t);
        sp.setPreferredSize(new Dimension(760, 260));
        JOptionPane.showMessageDialog(null, sp, "My software requests", JOptionPane.PLAIN_MESSAGE);
    }
}
