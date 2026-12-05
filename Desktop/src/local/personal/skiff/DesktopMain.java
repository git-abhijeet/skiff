package local.personal.skiff;
import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;
import org.json.*;
public final class DesktopMain {
    static File state(){String override=System.getenv("SKIFF_PEER_STATE");if(override!=null)return new File(override);String windows=System.getenv("LOCALAPPDATA");return new File(windows!=null?windows:System.getProperty("user.home"),windows!=null?"Skiff":System.getProperty("os.name").startsWith("Mac")?"Library/Application Support/Skiff/Peer":".skiff");}
    public static void main(String[] args)throws Exception {
        if(args.length>0&&args[0].equals("serve")){
            List<String> options=Arrays.asList(Arrays.copyOfRange(args,Math.min(3,args.length),args.length));
            boolean write=!options.contains("read");
            boolean delete=options.contains("delete");
            DesktopServer server=DesktopServer.start(new File(args[1]),new File(args[2]),new SharePermissions(true,write,delete));Runtime.getRuntime().addShutdownHook(new Thread(server::close));
            List<String> addresses=DesktopServer.addresses();if(options.contains("test-loopback"))addresses=Arrays.asList("127.0.0.1");
            if(addresses.isEmpty()){server.close();throw new IOException("Connect to Wi-Fi, Ethernet or Thunderbolt first");}
            JSONArray links=new JSONArray();for(String host:addresses)links.put(server.invitation(host));
            Map<String,CompletableFuture<Boolean>> requests=new ConcurrentHashMap<>();
            JSONObject ready=new JSONObject().put("links",links).put("name",server.deviceName);
            if(!options.contains("test-loopback"))try{
                server.pairing=new CodePairing.Host(server,(request,name)->{
                    CompletableFuture<Boolean> answer=new CompletableFuture<>();requests.put(request,answer);
                    event(new JSONObject().put("event","approval").put("request",request).put("name",name));
                    try{return answer.get(55,TimeUnit.SECONDS);}finally{requests.remove(request,answer);event(new JSONObject().put("event","approval-ended").put("request",request));}
                });
                ready.put("pairing",server.pairing.state());
            }catch(Exception error){ready.put("codeError","Short-code pairing is unavailable. Stop other Skiff shares on this computer and try again.");}
            event(ready);
            try(BufferedReader commands=new BufferedReader(new InputStreamReader(System.in,java.nio.charset.StandardCharsets.UTF_8))){
                String command;while((command=commands.readLine())!=null){
                    if(command.length()>4096)continue;
                    try{JSONObject value=new JSONObject(command);
                        if(value.optString("action").equals("renew")&&server.pairing!=null)event(new JSONObject().put("event","code").put("pairing",server.pairing.renew()));
                        else if(value.optString("action").equals("approval")){CompletableFuture<Boolean> answer=requests.get(value.optString("request"));if(answer!=null)answer.complete(value.optBoolean("accept",false));}
                    }catch(org.json.JSONException ignored){}
                }
            }finally{for(CompletableFuture<Boolean> answer:requests.values())answer.complete(false);server.close();}return;
        }
        if(args.length>0&&args[0].equals("pair-code")){
            try{JSONObject request=new JSONObject(new String(System.in.readNBytes(4097),java.nio.charset.StandardCharsets.UTF_8));String link=CodePairing.connect(request.getString("code"),request.getString("name"));event(new JSONObject().put("link",link));}
            catch(Exception error){System.err.println(error.getMessage()==null?"Could not pair. Try a new code.":error.getMessage());System.exit(1);}return;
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
        DesktopTheme.install();javax.swing.SwingUtilities.invokeLater(()->new DesktopWindow(state()).show());
    }
    static synchronized void event(JSONObject value){System.out.println(value);System.out.flush();}
}
