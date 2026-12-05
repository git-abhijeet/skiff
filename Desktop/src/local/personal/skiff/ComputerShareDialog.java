package local.personal.skiff;

import java.awt.*;
import java.awt.datatransfer.StringSelection;
import java.awt.image.BufferedImage;
import java.io.File;
import java.util.List;
import java.util.concurrent.FutureTask;
import javax.swing.*;
import com.google.zxing.BarcodeFormat;
import com.google.zxing.common.BitMatrix;

final class ComputerShareDialog {
    static boolean approve(JFrame frame, String name) throws Exception {
        FutureTask<Boolean> decision = new FutureTask<>(() -> {
            Window active = KeyboardFocusManager.getCurrentKeyboardFocusManager().getActiveWindow();
            Object[] choices = {"Decline", "Allow connection"};
            JOptionPane prompt = new JOptionPane(
                name + " entered your pairing code.\nAllow access to your shared folder with its selected permissions?",
                JOptionPane.QUESTION_MESSAGE, JOptionPane.DEFAULT_OPTION, null, choices, choices[0]);
            JDialog dialog = prompt.createDialog(active == null ? frame : active, "Allow this computer to connect?");
            Timer timeout = new Timer(50_000, event -> dialog.dispose()); timeout.setRepeats(false); timeout.start();
            try { dialog.setVisible(true); return choices[1].equals(prompt.getValue()); }
            finally { timeout.stop(); dialog.dispose(); }
        });
        SwingUtilities.invokeLater(decision);
        return decision.get(55, java.util.concurrent.TimeUnit.SECONDS);
    }

    static void show(JFrame frame, DesktopServer server, File folder, List<?> addresses) {
        JPanel panel = new JPanel(); panel.setLayout(new BoxLayout(panel, BoxLayout.Y_AXIS));
        panel.add(new JLabel("Sharing only: " + folder));
        panel.add(new JLabel("On the other laptop, choose Connect using code and enter:"));
        JLabel code = new JLabel(), expiry = new JLabel(); code.setFont(new Font(Font.MONOSPACED, Font.BOLD, 36));
        panel.add(code); panel.add(expiry);
        JButton renew = new JButton("New pairing code"); renew.setEnabled(server.pairing != null);
        renew.addActionListener(event -> server.pairing.renew()); panel.add(renew);
        panel.add(new JLabel("Approve the connection here when asked. Codes work once and expire in five minutes."));
        JPanel phone = new JPanel(); phone.setLayout(new BoxLayout(phone, BoxLayout.Y_AXIS));
        JComboBox<Object> networks = new JComboBox<>(addresses.toArray());
        JTextArea link = new JTextArea(4, 45); link.setLineWrap(true); link.setEditable(false);
        JLabel qr = new JLabel();
        Runnable updateQR = () -> {
            String invitation = server.invitation(networks.getSelectedItem().toString()); link.setText(invitation);
            try {
                BitMatrix matrix = new com.google.zxing.qrcode.QRCodeWriter().encode(invitation, BarcodeFormat.QR_CODE, 240, 240);
                BufferedImage image = new BufferedImage(240, 240, BufferedImage.TYPE_INT_RGB);
                for (int row = 0; row < 240; row++) for (int column = 0; column < 240; column++) image.setRGB(column, row, matrix.get(column, row) ? Color.BLACK.getRGB() : Color.WHITE.getRGB());
                qr.setIcon(new ImageIcon(image));
            } catch (Exception error) { qr.setText("QR unavailable. Use a pairing code or link."); }
        };
        networks.addActionListener(event -> updateQR.run()); updateQR.run();
        phone.add(networks); phone.add(qr); phone.add(new JScrollPane(link));
        JButton copy = new JButton("Copy pairing link"); copy.addActionListener(event -> Toolkit.getDefaultToolkit().getSystemClipboard().setContents(new StringSelection(link.getText()), null)); phone.add(copy);
        phone.setVisible(false);
        JToggleButton phones = new JToggleButton("Show phone QR / advanced link");
        phones.addActionListener(event -> { phone.setVisible(phones.isSelected()); Window dialog = SwingUtilities.getWindowAncestor(panel); if (dialog != null) dialog.pack(); });
        panel.add(phones); panel.add(phone);
        Runnable update = () -> {
            if (server.pairing == null) { code.setText("Code unavailable"); expiry.setText("Stop other Skiff shares on this computer, then restart sharing."); return; }
            org.json.JSONObject state = server.pairing.state();
            long remaining = Math.max(0, (state.getLong("expires") - System.currentTimeMillis()) / 1000);
            String value = state.getString("code");
            code.setText(value.isEmpty() ? "Code used" : remaining == 0 ? "Code expired" : value);
            expiry.setText(!value.isEmpty() && remaining > 0 ? "Expires in " + remaining + " seconds" : "Choose New pairing code to connect another laptop.");
        };
        update.run(); Timer timer = new Timer(1000, event -> update.run()); timer.start();
        try { JOptionPane.showMessageDialog(frame, panel, "Share this folder", JOptionPane.PLAIN_MESSAGE); }
        finally { timer.stop(); }
    }
}
