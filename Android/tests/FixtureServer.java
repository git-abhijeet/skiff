package local.personal.phonebridge;
import java.io.*;
import java.nio.file.*;
import java.security.*;
import java.util.*;
import javax.net.ssl.*;
public class FixtureServer {
 public static void main(String[] args)throws Exception {
  File base=new File(args[1]);File internal=new File(base,"internal"),card=new File(base,"EED2-A2C1");internal.mkdirs();card.mkdirs();
  KeyStore ks=KeyStore.getInstance("PKCS12");try(InputStream in=new FileInputStream(args[0])){ks.load(in,"fixture-only".toCharArray());}
  KeyManagerFactory km=KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());km.init(ks,"fixture-only".toCharArray());
  SSLContext tls=SSLContext.getInstance("TLS");tls.init(km.getKeyManagers(),null,new SecureRandom());
  String pin=BridgeServer.hex(MessageDigest.getInstance("SHA-256").digest(ks.getCertificate("fixture").getEncoded()));
  BridgeServer server=new BridgeServer(Arrays.asList(internal.getCanonicalFile(),card.getCanonicalFile()),"Fixture Android",tls,pin) {
   int connections=0;
   @Override void handle(java.net.Socket socket) {
    synchronized(this) { try { Files.writeString(new File(base,"connections.txt").toPath(),String.valueOf(++connections)); } catch(IOException e) { throw new RuntimeException(e); } }
    super.handle(socket);
   }
  };
  Runtime.getRuntime().addShutdownHook(new Thread(server::close));
  Files.writeString(new File(base,"pairing.txt").toPath(),"phonebridge://pair?host=127.0.0.1&port="+server.port+"&token="+server.token+"&pin="+server.pin);
  if(args.length>2) {
   java.awt.image.BufferedImage qr=javax.imageio.ImageIO.read(new File(args[2]));
   int width=qr.getWidth(),height=qr.getHeight();byte[] luminance=new byte[width*height];
   for(int y=0;y<height;y++)for(int x=0;x<width;x++){int rgb=qr.getRGB(x,y);luminance[y*width+x]=(byte)((((rgb>>16)&255)*299+((rgb>>8)&255)*587+(rgb&255)*114)/1000);}
   String invitation=LaptopQRDecoder.decode(luminance,width,height);
   LaptopInvitation valid=new LaptopInvitation(invitation);
   // Neither an incorrect QR key nor a different session id may claim the laptop.
   String wrongKey=BridgeServer.hex(new byte[32]);
   for(String bad:new String[]{invitation.replace(BridgeServer.hex(valid.key),wrongKey),invitation.replace(valid.id,"ffffffffffffffffffffffffffffffff")}) {
    try { new LaptopInvitation(bad).connect(server,"Invalid phone");throw new AssertionError("Invalid pairing accepted"); } catch(IOException expected) {}
   }
   valid.connect(server,"Fixture Android");
   Files.writeString(new File(base,"reverse-ack.txt").toPath(),"encrypted acknowledgement verified");
  }
  Thread.sleep(Long.MAX_VALUE);
 }
}
