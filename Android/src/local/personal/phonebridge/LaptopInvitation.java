package local.personal.phonebridge;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.*;
import javax.crypto.*;
import javax.crypto.spec.*;
import org.json.*;

// A short-lived QR supplies the one-time AES key out of band; neither credentials
// nor the key are sent unencrypted over the network. Files still use pinned TLS.
final class LaptopInvitation {
 final List<String> hosts;
 final int port;
 final byte[] key;
 final String id,name;
 LaptopInvitation(String link)throws Exception {
  URI uri=new URI(link.trim());
  if(!"phonebridge".equals(uri.getScheme())||!"connect".equals(uri.getHost()))throw new IOException("Scan the QR displayed on your laptop.");
  Map<String,String> query=new HashMap<>();
  if(uri.getRawQuery()!=null)for(String item:uri.getRawQuery().split("&")){String[] pair=item.split("=",2);if(pair.length!=2||query.put(URLDecoder.decode(pair[0],"UTF-8"),URLDecoder.decode(pair[1],"UTF-8"))!=null)throw new IOException("Invalid laptop QR");}
  hosts=Arrays.asList(query.getOrDefault("hosts","").split(","));port=Integer.parseInt(query.getOrDefault("port","0"));
  id=query.getOrDefault("id","");name=query.getOrDefault("name","My Mac");String hex=query.getOrDefault("key","");
  if(hosts.isEmpty()||hosts.size()>8||port<1024||port>65535||!hex.matches("[a-f0-9]{64}")||!id.matches("[a-f0-9]{32}"))throw new IOException("Invalid laptop QR. Generate a new one on the Mac.");
  for(String host:hosts)if(!localIPv4(host))throw new IOException("Pairing must use a local Wi-Fi address.");
  key=new byte[32];for(int i=0;i<32;i++)key[i]=(byte)Integer.parseInt(hex.substring(i*2,i*2+2),16);
 }
 static boolean localIPv4(String host) {
  try {
   String[] parts=host.split("\\.",-1);if(parts.length!=4)return false;int[] octets=new int[4];
   for(int i=0;i<4;i++){octets[i]=Integer.parseInt(parts[i]);if(octets[i]<0||octets[i]>255||!Integer.toString(octets[i]).equals(parts[i]))return false;}
   return octets[0]==10||octets[0]==127||(octets[0]==192&&octets[1]==168)||(octets[0]==172&&octets[1]>=16&&octets[1]<=31);
  }catch(Exception e){return false;}
 }
 byte[] seal(byte[] data)throws Exception {
  byte[] nonce=new byte[12];new SecureRandom().nextBytes(nonce);
  Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");cipher.init(Cipher.ENCRYPT_MODE,new SecretKeySpec(key,"AES"),new GCMParameterSpec(128,nonce));cipher.updateAAD(id.getBytes(StandardCharsets.UTF_8));
  byte[] encrypted=cipher.doFinal(data),combined=new byte[nonce.length+encrypted.length];System.arraycopy(nonce,0,combined,0,nonce.length);System.arraycopy(encrypted,0,combined,nonce.length,encrypted.length);return combined;
 }
 byte[] open(byte[] data)throws Exception {
  if(data.length<28)throw new IOException("Invalid pairing acknowledgement");
  Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");cipher.init(Cipher.DECRYPT_MODE,new SecretKeySpec(key,"AES"),new GCMParameterSpec(128,Arrays.copyOfRange(data,0,12)));cipher.updateAAD(id.getBytes(StandardCharsets.UTF_8));return cipher.doFinal(Arrays.copyOfRange(data,12,data.length));
 }
 void connect(BridgeServer server,String phoneName)throws Exception {
  Exception last=null;
  for(String host:hosts) {
   try(Socket socket=new Socket()) {
    socket.connect(new InetSocketAddress(host,port),2500);socket.setSoTimeout(5000);
    String phoneHost=socket.getLocalAddress().getHostAddress();
    if(!localIPv4(phoneHost))throw new IOException("No local phone address");
    String link="phonebridge://pair?host="+phoneHost+"&port="+server.port+"&token="+server.token+"&pin="+server.pin;
    JSONObject offer=new JSONObject().put("link",link).put("name",phoneName);
    byte[] encrypted=seal(offer.toString().getBytes(StandardCharsets.UTF_8));
    DataOutputStream output=new DataOutputStream(socket.getOutputStream());output.writeInt(encrypted.length);output.write(encrypted);output.flush();
    DataInputStream input=new DataInputStream(socket.getInputStream());int length=input.readInt();if(length<28||length>8192)throw new IOException("Invalid pairing acknowledgement");byte[] ack=new byte[length];input.readFully(ack);
    if(!new JSONObject(new String(open(ack),StandardCharsets.UTF_8)).optBoolean("accepted"))throw new IOException("Laptop did not accept pairing");
    return;
   }catch(Exception e){last=e;}
  }
  throw new IOException("Could not reach the laptop. Keep its QR open, connect both devices to the same Wi-Fi or hotspot, and scan a new QR.",last);
 }
}
