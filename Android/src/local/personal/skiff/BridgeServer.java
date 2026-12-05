package local.personal.skiff;
import java.io.*;
import java.net.*;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import javax.net.ssl.*;
import org.json.*;
public class BridgeServer {
        final String token,pin;
        final int port;
        final SSLServerSocket listener;
        final List<File> roots=new ArrayList<>();
        final Set<Socket> sockets=ConcurrentHashMap.newKeySet();
        final ThreadPoolExecutor workers=new ThreadPoolExecutor(4,8,30,TimeUnit.SECONDS,new ArrayBlockingQueue<>(32));
        volatile boolean running=true;
        final String deviceName;
        final SharePermissions permissions;
        String platform() { return "android"; }
        String storageName(int index) { return index==0?"Internal storage":"Memory card"; }
        BridgeServer(List<File> storageRoots,String name,SSLContext tls,String fingerprint)throws Exception {
            this(storageRoots,name,tls,fingerprint,SharePermissions.fullAccess());
        }
        BridgeServer(List<File> storageRoots,String name,SSLContext tls,String fingerprint,SharePermissions permissions)throws Exception {
            roots.addAll(storageRoots);deviceName=name;pin=fingerprint;this.permissions=permissions;
            listener=(SSLServerSocket)tls.getServerSocketFactory().createServerSocket(0);port=listener.getLocalPort();
            listener.setEnabledProtocols(new String[]{"TLSv1.2"});
            byte[] secret=new byte[32];new SecureRandom().nextBytes(secret);token=hex(secret);
            new Thread(() -> { while(running)try { Socket socket=listener.accept();sockets.add(socket);try { workers.execute(() -> handle(socket)); } catch(RejectedExecutionException e) { sockets.remove(socket);socket.close(); } }catch(IOException e){if(running)close();} },"Skiff-listener").start();
        }
        static String hex(byte[] data) { StringBuilder b=new StringBuilder();for(byte n:data)b.append(String.format(Locale.US,"%02x",n&255));return b.toString(); }
        void close(){running=false;try{listener.close();}catch(Exception ignored){}for(Socket s:sockets)try{s.close();}catch(Exception ignored){}workers.shutdownNow();}
        File resolve(String path)throws Exception {
            if(path==null)throw new IOException("Missing path");
            for(String part:path.split("/"))if(part.startsWith(".skiff-transfer-"))throw new IOException("Reserved transfer path");
            String mapped=path.equals("/sdcard")||path.startsWith("/sdcard/")?roots.get(0).getPath()+path.substring(7):path;
            File f=new File(mapped).getCanonicalFile();
            for(File root:roots) if(f.equals(root)||f.getPath().startsWith(root.getPath()+"/")) {
                String rel=f.getPath().substring(root.getPath().length());
                if(rel.equals("/Android/data")||rel.startsWith("/Android/data/")||rel.equals("/Android/obb")||rel.startsWith("/Android/obb/"))throw new IOException("Android protects this app folder. Use the app’s own backup feature.");
                return f;
            }
            throw new IOException("Path outside shared storage");
        }
        String virtual(File f)throws Exception {String p=f.getCanonicalPath(),base=roots.get(0).getPath();return p.equals(base)||p.startsWith(base+"/")?"/sdcard"+p.substring(base.length()):p;}
        JSONObject entry(File f)throws Exception { if(!f.exists()||!f.canRead())throw new IOException("File is unavailable or unreadable");return new JSONObject().put("path",virtual(f)).put("directory",f.isDirectory()).put("size",f.isFile()?f.length():0); }
        void tree(File f,JSONArray result,int depth)throws Exception {
            if(depth>128||result.length()>250000)throw new IOException("Folder is too large or too deeply nested");
            resolve(virtual(f));result.put(entry(f));
            if(f.isDirectory()) { File[] files=f.listFiles();if(files==null)throw new IOException("Could not read every file");for(File child:files) {
                if(child.getName().startsWith(".skiff-transfer-"))continue;
                if(!child.getAbsolutePath().equals(child.getCanonicalPath()))throw new IOException("Symbolic links are unsupported");tree(child,result,depth+1);
            } }
        }
        String line(InputStream in)throws IOException{return BridgeHttp.line(in);}
        void reply(OutputStream out,int code,String type,byte[] data)throws IOException{BridgeHttp.reply(out,code,type,data);}
        void headers(OutputStream out,int code,String type,long size)throws IOException{BridgeHttp.headers(out,code,type,size);}
        void remove(File f)throws Exception {if(f.isDirectory()){File[] c=f.listFiles();if(c==null)throw new IOException("Cannot read folder");for(File child:c){
            // Staged uploads inside a removed folder go with it; their names are otherwise unreachable.
            if(child.getName().startsWith(".skiff-transfer-")&&!java.nio.file.Files.isSymbolicLink(child.toPath())&&child.isFile()){if(!child.delete())throw new IOException("Could not delete staged upload");continue;}
            resolve(virtual(child));remove(child);}}if(!f.delete())throw new IOException("Could not delete "+f.getName());}
        void handle(Socket socket) {
            try {
                socket.setTcpNoDelay(true);
                socket.setSoTimeout(120000);
                InputStream input=new BufferedInputStream(socket.getInputStream(),256*1024);
                OutputStream output=new BufferedOutputStream(socket.getOutputStream(),256*1024);
                // Reuse TLS for a folder, but bound idle time and requests to release workers.
                for(int i=0;running&&i<128;i++) {
                    socket.setSoTimeout(i==0?120000:3000);
                    String first=line(input);
                    socket.setSoTimeout(120000);
                    if(!handleRequest(input,output,first))break;
                }
            }catch(Exception ignored) {
            }finally{sockets.remove(socket);try{socket.close();}catch(Exception ignored){}}
        }
        static final class Upload {final File partial,meta;final long size;final String hash;Upload(File p,File m,long s,String h){partial=p;meta=m;size=s;hash=h;}}
        Upload upload(File target,Map<String,String> headers)throws Exception{
            String id=headers.getOrDefault("x-skiff-transfer",""),hash=headers.getOrDefault("x-skiff-sha256","");long size=Long.parseLong(headers.getOrDefault("x-skiff-size","-1"));
            if(!id.matches("[a-f0-9]{64}")||!hash.matches("[a-f0-9]{64}")||size<0)throw new IOException("Invalid recovery information");
            if(target.exists())throw new IOException("Destination already exists");File parent=target.getParentFile();if(!parent.isDirectory()||!parent.canWrite())throw new IOException("Folder not writable");
            File partial=new File(parent,".skiff-transfer-"+id+".partial"),meta=new File(parent,".skiff-transfer-"+id+".json");
            if(java.nio.file.Files.isSymbolicLink(partial.toPath())||java.nio.file.Files.isSymbolicLink(meta.toPath()))throw new IOException("Unsafe partial file");
            if(meta.isFile()){
                if(meta.length()>8192)throw new IOException("Invalid recovery journal");JSONObject saved=new JSONObject(new String(java.nio.file.Files.readAllBytes(meta.toPath()),"UTF-8"));
                if(!saved.getString("path").equals(virtual(target))||saved.getLong("size")!=size||!saved.getString("sha256").equals(hash)||!partial.isFile()||partial.length()>size)throw new IOException("Partial file belongs to a different transfer");
            }else{
                if(!partial.createNewFile())throw new IOException("Unrelated partial file already exists");
                try{java.nio.file.Files.write(meta.toPath(),new JSONObject().put("path",virtual(target)).put("size",size).put("sha256",hash).toString().getBytes("UTF-8"),java.nio.file.StandardOpenOption.CREATE_NEW);}catch(Exception e){partial.delete();throw e;}
            }
            return new Upload(partial,meta,size,hash);
        }
        static String fileHash(File file)throws Exception{
            MessageDigest digest=MessageDigest.getInstance("SHA-256");try(InputStream in=new FileInputStream(file)){byte[] b=new byte[256*1024];int n;while((n=in.read(b))!=-1)digest.update(b,0,n);}return hex(digest.digest());
        }
        void writeBody(InputStream input,File partial,long size,boolean append)throws Exception{
            try(OutputStream dest=new BufferedOutputStream(new FileOutputStream(partial,append),256*1024)){byte[] buffer=new byte[256*1024];long left=size;while(left>0){int n=input.read(buffer,0,(int)Math.min(buffer.length,left));if(n<0)throw new EOFException("Upload interrupted; choose the same source and destination to resume");dest.write(buffer,0,n);left-=n;}}
        }
        boolean handleRequest(InputStream input,OutputStream output,String first) {
            boolean responseStarted=false;
            try {
                String[] request=first.split(" ");if(request.length!=3||!request[2].equals("HTTP/1.1"))throw new IOException("Invalid request");
                Map<String,String> h=new HashMap<>();for(int i=0;i<64;i++){String row=line(input);if(row.isEmpty())break;int colon=row.indexOf(':');if(colon<1)throw new IOException("Invalid header");if(h.put(row.substring(0,colon).toLowerCase(Locale.ROOT),row.substring(colon+1).trim())!=null)throw new IOException("Duplicate header");if(i==63)throw new IOException("Too many headers");}
                boolean keepOpen=!h.getOrDefault("connection","").equalsIgnoreCase("close");
                if(h.containsKey("transfer-encoding"))throw new IOException("Chunked requests unsupported");
                if(!request[0].equals("PUT")&&Long.parseLong(h.getOrDefault("content-length","0"))!=0)throw new IOException("Unexpected request body");
                String auth=h.getOrDefault("authorization","");
                if(!MessageDigest.isEqual(auth.getBytes("UTF-8"),("Bearer "+token).getBytes("UTF-8"))){reply(output,401,"text/plain","Pair again using the phone QR.".getBytes("UTF-8"));return false;}
                URI uri=new URI(request[1]);String endpoint=uri.getPath();String method=request[0];String path=null;
                if(uri.getRawQuery()!=null)for(String pair:uri.getRawQuery().split("&")){String[] kv=pair.split("=",2);if(kv[0].equals("path")&&kv.length==2)path=URLDecoder.decode(kv[1],"UTF-8");}
                 permissions.authorize(endpoint,method);
                if(endpoint.equals("/v1/info")&&method.equals("GET")){
                    JSONArray stores=new JSONArray();for(int i=0;i<roots.size();i++)stores.put(new JSONObject().put("path",i==0?"/sdcard":roots.get(i).getPath()).put("name",storageName(i)));
                     reply(output,200,"application/json",new JSONObject().put("name",deviceName).put("platform",platform()).put("capabilities",new JSONArray().put("sha256").put("range").put("resume-upload")).put("permissions",permissions.json()).put("storages",stores).toString().getBytes("UTF-8"));return keepOpen;
                }
                File f=resolve(path);
                if(endpoint.equals("/v1/hash")&&method.equals("GET")){
                    if(!f.isFile()||!f.canRead())throw new IOException("File unavailable");
                    MessageDigest digest=MessageDigest.getInstance("SHA-256");long length=f.length(),modified=f.lastModified();
                    try(InputStream source=new FileInputStream(f)){byte[] buffer=new byte[256*1024];int n;while((n=source.read(buffer))!=-1)digest.update(buffer,0,n);}
                    if(length!=f.length()||modified!=f.lastModified())throw new IOException("Source changed during verification");
                    reply(output,200,"application/json",new JSONObject().put("size",length).put("sha256",hex(digest.digest())).toString().getBytes("UTF-8"));return keepOpen;
                }
                if(endpoint.equals("/v1/exists")&&method.equals("GET")){reply(output,200,"text/plain",(f.exists()?"EXISTS":"ABSENT").getBytes("UTF-8"));return keepOpen;}
                if(endpoint.equals("/v1/list")&&method.equals("GET")){
                    File[] children=f.listFiles();if(children==null)throw new IOException("Cannot read this folder");JSONArray list=new JSONArray();for(File child:children)if(!child.getName().startsWith(".skiff-transfer-"))list.put(entry(child));reply(output,200,"application/json",list.toString().getBytes("UTF-8"));return keepOpen;
                }
                if(endpoint.equals("/v1/tree")&&method.equals("GET")){JSONArray list=new JSONArray();tree(f,list,0);reply(output,200,"application/json",list.toString().getBytes("UTF-8"));return keepOpen;}
                if(endpoint.equals("/v1/file")&&method.equals("GET")){
                    if(!f.isFile()||!f.canRead())throw new IOException("File unavailable");long offset=0;
                    if(h.containsKey("range")){String range=h.get("range");if(!range.matches("bytes=[0-9]+-"))throw new IOException("Invalid range");offset=Long.parseLong(range.substring(6,range.length()-1));if(offset>f.length())throw new IOException("Range outside file");}
                    long remaining=f.length()-offset;headers(output,200,"application/octet-stream",remaining);responseStarted=true;
                    try(InputStream source=new FileInputStream(f)){long skip=offset;while(skip>0){long n=source.skip(skip);if(n==0)throw new EOFException();skip-=n;}byte[] buffer=new byte[256*1024];while(remaining>0){int n=source.read(buffer,0,(int)Math.min(buffer.length,remaining));if(n<0)throw new EOFException();output.write(buffer,0,n);remaining-=n;}}output.flush();return keepOpen;
                }
                if(endpoint.equals("/v1/mkdir")&&method.equals("POST")){if(f.exists()||!f.mkdir())throw new IOException("Folder exists or cannot be created");reply(output,200,"text/plain",new byte[0]);return keepOpen;}
                if(endpoint.equals("/v1/upload-status")&&method.equals("GET")){
                    synchronized(this){Upload u=upload(f,h);reply(output,200,"application/json",new JSONObject().put("offset",u.partial.length()).toString().getBytes("UTF-8"));}return keepOpen;
                }
                if(endpoint.equals("/v1/file")&&method.equals("PUT")){
                    long size=Long.parseLong(h.getOrDefault("content-length","-1"));if(size<0)throw new IOException("Missing upload size");
                    File parent=f.getParentFile();if(!parent.isDirectory()||!parent.canWrite())throw new IOException("Folder not writable");
                    if(h.containsKey("x-skiff-transfer")){
                        synchronized(this){
                            Upload u=upload(f,h);long offset=Long.parseLong(h.getOrDefault("x-skiff-offset","-1"));
                            if(offset!=u.partial.length()||size!=u.size-offset)throw new IOException("Resume offset changed. Retry this transfer");
                            writeBody(input,u.partial,size,true);
                            if(u.partial.length()!=u.size||!fileHash(u.partial).equals(u.hash)){u.partial.delete();u.meta.delete();throw new IOException("Verification failed. Retry to copy this file again");}
                            java.nio.file.Files.move(u.partial.toPath(),f.toPath());u.meta.delete();
                        }
                    }else{
                        File partial;
                        synchronized(this){if(f.exists())throw new IOException("Destination already exists");partial=File.createTempFile(".skiff-transfer-",".partial",parent);}
                        try{writeBody(input,partial,size,false);java.nio.file.Files.move(partial.toPath(),f.toPath());}finally{partial.delete();}
                    }
                    reply(output,200,"text/plain",new byte[0]);return keepOpen;
                }
                if(endpoint.equals("/v1/delete")&&method.equals("POST")){if(roots.contains(f))throw new IOException("Cannot delete storage root");remove(f);reply(output,200,"text/plain",new byte[0]);return keepOpen;}
                throw new IOException("Unsupported request");
            }catch(Exception e){if(!responseStarted)try{reply(output,400,"text/plain",String.valueOf(e.getMessage()).getBytes("UTF-8"));}catch(Exception ignored){}
                // Never reuse a connection after an error: an unread upload body could remain.
                return false;
            }
        }
    }
