package local.personal.phonebridge;
import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.util.*;
import org.json.*;
public final class DesktopMain {
    static File state(){String override=System.getenv("PHONEBRIDGE_PEER_STATE");if(override!=null)return new File(override);String windows=System.getenv("LOCALAPPDATA");return new File(windows!=null?windows:System.getProperty("user.home"),windows!=null?"PhoneBridge":System.getProperty("os.name").startsWith("Mac")?"Library/Application Support/PhoneBridge/Peer":".phonebridge");}
    public static void main(String[] args)throws Exception {
        if(args.length>0&&args[0].equals("serve")){
            List<String> options=Arrays.asList(Arrays.copyOfRange(args,Math.min(3,args.length),args.length));
            boolean write=!options.contains("read");
            boolean delete=options.contains("delete");
            DesktopServer server=DesktopServer.start(new File(args[1]),new File(args[2]),new SharePermissions(true,write,delete));Runtime.getRuntime().addShutdownHook(new Thread(server::close));
            List<String> addresses=DesktopServer.addresses();if(options.contains("test-loopback"))addresses=Arrays.asList("127.0.0.1");
            if(addresses.isEmpty()){server.close();throw new IOException("Connect to Wi-Fi, Ethernet or Thunderbolt first");}
            JSONArray links=new JSONArray();for(String host:addresses)links.put(server.invitation(host));
            System.out.println(new JSONObject().put("links",links).put("name",server.deviceName));System.out.flush();
            try{while(System.in.read()!=-1){}}finally{server.close();}return;
        }
        if(args.length>0&&(args[0].equals("transfer")||args[0].equals("preflight"))){
            String input=new String(System.in.readAllBytes(),"UTF-8");JSONObject request=new JSONObject(input);
            try(PeerClient client=new PeerClient(request.getString("link"))){
                PeerTransfers transfers=new PeerTransfers(client,new File(state(),"recovery"));
                String source=request.getString("source"),parent=request.getString("parent");boolean upload=request.getBoolean("upload");
                if(args[0].equals("preflight")){System.out.println(transfers.canStart(upload,source,parent)?"ALLOWED":"EXISTS");return;}
                long start=System.nanoTime();long[] meter={0,0,-1};
                PeerClient.Progress progress=(n,total)->{long now=System.nanoTime();if(meter[2]<0){meter[2]=n;meter[0]=now;}meter[1]=n;if(now-meter[0]>150000000||n==total){System.out.printf(java.util.Locale.ROOT,"[%.3f%%]\n",total==0?100:Math.min(100,n*100.0/total));System.out.flush();meter[0]=now;}};
                if(upload)transfers.upload(new File(source),parent,progress);else transfers.download(source,new File(parent),progress);
                System.out.printf(java.util.Locale.ROOT,"Verified copy complete · %.1f MB/s\n",Math.max(0,meter[1]-meter[2])/Math.max(.001,(System.nanoTime()-start)/1e9)/1e6);
            }catch(Exception e){System.err.println(e.getMessage());System.exit(1);}return;
        }
        javax.swing.SwingUtilities.invokeLater(()->new DesktopWindow(state()).show());
    }
}
