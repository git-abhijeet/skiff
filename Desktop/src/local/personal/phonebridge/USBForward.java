package local.personal.phonebridge;
import java.io.*;
import java.net.*;
import java.util.*;
/** Forwards the authenticated phone server through the selected Android USB device. */
final class USBForward implements AutoCloseable {
    final File adb;final String serial;int port;
    USBForward(File adb,String serial){this.adb=adb;this.serial=serial;}
    static String run(File adb,String...args)throws Exception{
        List<String> command=new ArrayList<>();command.add(adb.getPath());command.addAll(Arrays.asList(args));Process p=new ProcessBuilder(command).redirectErrorStream(true).start();String output=new String(p.getInputStream().readAllBytes(),"UTF-8");if(p.waitFor()!=0)throw new IOException(output.trim());return output.trim();
    }
    String connect(String invitation)throws Exception{PeerLink link=new PeerLink(invitation);port=Integer.parseInt(run(adb,"-s",serial,"forward","tcp:0","tcp:"+link.port));return "phonebridge://pair?host=127.0.0.1&port="+port+"&token="+link.token+"&pin="+link.pin;}
    public void close(){if(port>0)try{run(adb,"-s",serial,"forward","--remove","tcp:"+port);}catch(Exception ignored){}port=0;}
    static File bundled()throws Exception{File jar=new File(DesktopMain.class.getProtectionDomain().getCodeSource().getLocation().toURI());return new File(jar.getParentFile(),"platform-tools/adb"+(System.getProperty("os.name").startsWith("Windows")?".exe":""));}
}
