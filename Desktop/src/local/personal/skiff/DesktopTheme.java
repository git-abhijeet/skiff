package local.personal.skiff;

import java.awt.*;
import java.awt.geom.Path2D;
import javax.swing.*;
import javax.swing.border.EmptyBorder;
import javax.swing.plaf.ComponentUI;
import javax.swing.plaf.ColorUIResource;
import javax.swing.plaf.FontUIResource;
import javax.swing.plaf.basic.BasicButtonUI;
import javax.swing.plaf.metal.DefaultMetalTheme;
import javax.swing.plaf.metal.MetalLookAndFeel;

public final class DesktopTheme {
    static final Color BACKGROUND=new Color(8,14,28),SURFACE=new Color(18,29,48),BORDER=new Color(37,53,79),TEXT=new Color(242,247,255),MUTED=new Color(164,183,208),BLUE=new Color(49,115,255),CYAN=new Color(94,212,255);

    static void install() throws Exception {
        MetalLookAndFeel.setCurrentTheme(new DefaultMetalTheme(){
            protected ColorUIResource getPrimary1(){return new ColorUIResource(BORDER);}
            protected ColorUIResource getPrimary2(){return new ColorUIResource(BLUE);}
            protected ColorUIResource getPrimary3(){return new ColorUIResource(new Color(27,53,84));}
            protected ColorUIResource getSecondary1(){return new ColorUIResource(BORDER);}
            protected ColorUIResource getSecondary2(){return new ColorUIResource(BORDER);}
            protected ColorUIResource getSecondary3(){return new ColorUIResource(SURFACE);}
            public ColorUIResource getBlack(){return new ColorUIResource(TEXT);}
            public ColorUIResource getWhite(){return new ColorUIResource(SURFACE);}
            public ColorUIResource getWindowBackground(){return new ColorUIResource(BACKGROUND);}
            public ColorUIResource getWindowTitleForeground(){return new ColorUIResource(TEXT);}
            public ColorUIResource getUserTextColor(){return new ColorUIResource(TEXT);}
            public ColorUIResource getControlTextColor(){return new ColorUIResource(TEXT);}
        });
        UIManager.setLookAndFeel(new MetalLookAndFeel());
        for(String key:new String[]{"Button.font","Label.font","List.font","TextField.font","TextArea.font","ComboBox.font","MenuItem.font","CheckBox.font","ToggleButton.font","OptionPane.messageFont","OptionPane.buttonFont"})UIManager.put(key,new FontUIResource(Font.SANS_SERIF,Font.PLAIN,13));
        for(String key:new String[]{"Panel.background","OptionPane.background","ComboBox.background","MenuItem.background","PopupMenu.background"})UIManager.put(key,new ColorUIResource(SURFACE));
        for(String key:new String[]{"Label.foreground","List.foreground","TextField.foreground","TextArea.foreground","ComboBox.foreground","CheckBox.foreground","MenuItem.foreground","OptionPane.messageForeground","ProgressBar.foreground"})UIManager.put(key,new ColorUIResource(TEXT));
        for(String key:new String[]{"List.background","TextField.background","TextArea.background","Viewport.background"})UIManager.put(key,new ColorUIResource(BACKGROUND));
        UIManager.put("List.selectionBackground",new ColorUIResource(new Color(27,53,84)));UIManager.put("List.selectionForeground",new ColorUIResource(TEXT));
        UIManager.put("TextField.caretForeground",new ColorUIResource(CYAN));UIManager.put("TextArea.caretForeground",new ColorUIResource(CYAN));
        UIManager.put("ProgressBar.foreground",new ColorUIResource(BLUE));UIManager.put("ProgressBar.background",new ColorUIResource(BORDER));
        UIManager.put("ScrollPane.border",new EmptyBorder(8,0,8,0));UIManager.put("ButtonUI",ButtonUI.class.getName());
        UIManager.put("FileView.directoryIcon",fileIcon(true));UIManager.put("FileView.fileIcon",fileIcon(false));
    }

    static JPanel panel(LayoutManager layout){return new Card(layout);}
    static JLabel eyebrow(String text){JLabel label=new JLabel(text);label.setFont(new Font(Font.SANS_SERIF,Font.BOLD,10));label.setForeground(CYAN);label.setAlignmentX(Component.LEFT_ALIGNMENT);return label;}
    static void primary(JButton button){button.putClientProperty("skiff.primary",Boolean.TRUE);}
    static void pane(JPanel panel,JLabel title,JLabel location,JLabel size,JList<?> list){
        panel.setBorder(new EmptyBorder(18,18,14,18));panel.setMinimumSize(new Dimension(340,240));
        title.setFont(new Font(Font.SANS_SERIF,Font.BOLD,20));title.setBorder(new EmptyBorder(0,0,10,0));
        title.setAlignmentX(Component.LEFT_ALIGNMENT);location.setAlignmentX(Component.LEFT_ALIGNMENT);size.setAlignmentX(Component.LEFT_ALIGNMENT);
        location.setFont(new Font(Font.MONOSPACED,Font.PLAIN,11));location.setForeground(MUTED);location.setBorder(new EmptyBorder(0,0,8,0));
        size.setFont(new Font(Font.SANS_SERIF,Font.PLAIN,12));size.setForeground(MUTED);size.setBorder(new EmptyBorder(10,0,8,0));
        list.setFixedCellHeight(42);
    }

    static Icon fileIcon(boolean folder){return new Icon(){
        public int getIconWidth(){return 24;}public int getIconHeight(){return 24;}
        public void paintIcon(Component component,Graphics graphics,int left,int top){Graphics2D canvas=(Graphics2D)graphics.create();canvas.translate(left,top);canvas.setRenderingHint(RenderingHints.KEY_ANTIALIASING,RenderingHints.VALUE_ANTIALIAS_ON);
            if(folder){canvas.setColor(CYAN);canvas.fillRoundRect(2,4,9,7,3,3);canvas.setColor(BLUE);canvas.fillRoundRect(2,8,20,14,4,4);}
            else{canvas.setColor(MUTED);Path2D path=new Path2D.Float();path.moveTo(5,2);path.lineTo(14,2);path.lineTo(20,8);path.lineTo(20,22);path.lineTo(5,22);path.closePath();canvas.fill(path);canvas.setColor(SURFACE);canvas.drawLine(8,12,16,12);canvas.drawLine(8,16,14,16);}canvas.dispose();}
    };}

    public static final class ButtonUI extends BasicButtonUI {
        public static ComponentUI createUI(JComponent component){return new ButtonUI();}
        @Override protected void installDefaults(AbstractButton button){super.installDefaults(button);button.setOpaque(false);button.setContentAreaFilled(false);button.setBorder(new EmptyBorder(10,15,10,15));button.setForeground(TEXT);button.setRolloverEnabled(true);}
        @Override public void paint(Graphics graphics,JComponent component){AbstractButton button=(AbstractButton)component;Graphics2D canvas=(Graphics2D)graphics.create();canvas.setRenderingHint(RenderingHints.KEY_ANTIALIASING,RenderingHints.VALUE_ANTIALIAS_ON);
            boolean primary=Boolean.TRUE.equals(button.getClientProperty("skiff.primary"));Color fill=primary?BLUE:new Color(24,39,62);
            if(!button.isEnabled())fill=BORDER;else if(button.getModel().isPressed())fill=fill.darker();else if(button.getModel().isRollover())fill=fill.brighter();
            canvas.setColor(fill);canvas.fillRoundRect(0,0,component.getWidth()-1,component.getHeight()-1,14,14);canvas.setColor(button.hasFocus()?CYAN:BORDER);canvas.drawRoundRect(0,0,component.getWidth()-1,component.getHeight()-1,14,14);canvas.dispose();super.paint(graphics,component);}
    }

    private static final class Card extends JPanel {
        Card(LayoutManager layout){super(layout);setOpaque(false);setBorder(new EmptyBorder(16,18,16,18));}
        @Override protected void paintComponent(Graphics graphics){Graphics2D canvas=(Graphics2D)graphics.create();canvas.setRenderingHint(RenderingHints.KEY_ANTIALIASING,RenderingHints.VALUE_ANTIALIAS_ON);canvas.setColor(SURFACE);canvas.fillRoundRect(0,0,getWidth()-1,getHeight()-1,22,22);canvas.setColor(BORDER);canvas.drawRoundRect(0,0,getWidth()-1,getHeight()-1,22,22);canvas.dispose();super.paintComponent(graphics);}
    }
}
