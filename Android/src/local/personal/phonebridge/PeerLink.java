package local.personal.phonebridge;
import java.io.*;
import java.net.*;
import java.util.*;
public final class PeerLink {
    final String host, token, pin;
    final int port;
    public PeerLink(String text)throws IOException {
        try {
            URI uri=new URI(text.trim());
            if(!"phonebridge".equals(uri.getScheme())||!"pair".equals(uri.getHost()))throw new IOException("Use a PhoneBridge pairing link");
            Map<String,String> values=new HashMap<>();
            for(String pair:uri.getRawQuery().split("&")){String[] kv=pair.split("=",2);if(kv.length!=2||values.put(kv[0],URLDecoder.decode(kv[1],"UTF-8"))!=null)throw new IOException("Invalid pairing link");}
            host=values.get("host");port=Integer.parseInt(values.get("port"));token=values.get("token");pin=values.get("pin");
            if(!local(host)||port<1024||port>65535||token==null||!token.matches("[a-fA-F0-9]{64}")||pin==null||!pin.matches("[a-fA-F0-9]{64}"))throw new IOException("Invalid local pairing link");
        }catch(Exception e){throw new IOException("Invalid PhoneBridge pairing link",e);}
    }
    public static boolean local(String host) {
        if(host==null)return false;String[] parts=host.split("\\.");if(parts.length!=4)return false;
        int[] n=new int[4];try {for(int i=0;i<4;i++){n[i]=Integer.parseInt(parts[i]);if(n[i]<0||n[i]>255||!parts[i].equals(String.valueOf(n[i])))return false;}}catch(Exception e){return false;}
        return n[0]==10||n[0]==127||(n[0]==192&&n[1]==168)||(n[0]==172&&n[1]>=16&&n[1]<=31)||(n[0]==169&&n[1]==254);
    }
}
