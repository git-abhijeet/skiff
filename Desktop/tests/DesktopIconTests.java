package local.personal.skiff;

import java.awt.image.BufferedImage;
import java.io.InputStream;
import javax.imageio.ImageIO;

public final class DesktopIconTests {
    public static void main(String[] arguments) throws Exception {
        DesktopTheme.install();
        javax.swing.JButton action=new javax.swing.JButton("Connect using code");DesktopTheme.primary(action);
        if(!(action.getUI() instanceof DesktopTheme.ButtonUI))throw new AssertionError("The desktop button theme is not installed");
        if(!javax.swing.UIManager.getColor("List.background").equals(DesktopTheme.BACKGROUND))throw new AssertionError("File browser does not use the shared navy palette");
        action.setSize(220,44);BufferedImage rendered=new BufferedImage(220,44,BufferedImage.TYPE_INT_ARGB);java.awt.Graphics2D graphics=rendered.createGraphics();action.paint(graphics);graphics.dispose();
        if((rendered.getRGB(20,20)&0xFFFFFF)!=(DesktopTheme.BLUE.getRGB()&0xFFFFFF))throw new AssertionError("Primary desktop action is not blue");
        if(DesktopTheme.fileIcon(true).getIconWidth()!=24)throw new AssertionError("Desktop file icons are missing");
        for (int size : new int[]{32, 64, 128, 256}) {
            try (InputStream input = DesktopWindow.class.getResourceAsStream("/icons/Skiff-" + size + ".png")) {
                if (input == null) throw new AssertionError("Packaged app icon is missing: " + size);
                BufferedImage image = ImageIO.read(input);
                if (image == null || image.getWidth() != size || image.getHeight() != size) throw new AssertionError("Invalid app icon size: " + size);
                if (!image.getColorModel().hasAlpha() || image.getRGB(0, 0) >>> 24 != 0) throw new AssertionError("Desktop icon outer margin must be transparent");
                if (image.getRGB(size / 2, size / 2) >>> 24 != 255) throw new AssertionError("Desktop icon tile must be opaque");
            }
        }
        System.out.println("Packaged desktop app icons passed at all four resolutions.");
    }
}
