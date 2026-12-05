package local.personal.skiff;
import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.security.*;
import java.security.cert.*;
import java.util.*;
import javax.net.ssl.*;
import org.json.*;
/** Common pinned-TLS transport; contains no desktop or Android UI dependencies. */
public final class PeerClient implements AutoCloseable {
    public interface Progress { void update(long copied,long total); }
    final PeerLink link;
    final SSLSocketFactory sockets;
    volatile boolean cancelled;
    volatile HttpsURLConnection active;
    public PeerClient(String invitation)throws Exception {
        link=new PeerLink(invitation);
        X509TrustManager trust=new X509TrustManager(){
            public X509Certificate[] getAcceptedIssuers(){return new X509Certificate[0];}
            public void checkClientTrusted(X509Certificate[] c,String a)throws CertificateException{throw new CertificateException("Not a server");}
            public void checkServerTrusted(X509Certificate[] chain,String auth)throws CertificateException{
                try{if(chain.length==0||!MessageDigest.isEqual(hex(MessageDigest.getInstance("SHA-256").digest(chain[0].getEncoded())).getBytes("UTF-8"),link.pin.toLowerCase(Locale.ROOT).getBytes("UTF-8")))throw new CertificateException("The device certificate does not match its pairing link");}
                catch(CertificateException e){throw e;}catch(Exception e){throw new CertificateException(e);}
            }
        };
        SSLContext context=SSLContext.getInstance("TLS");context.init(null,new TrustManager[]{trust},new SecureRandom());sockets=context.getSocketFactory();
    }
    public void cancel(){cancelled=true;HttpsURLConnection c=active;if(c!=null)c.disconnect();}
    public void close(){cancel();}
    void check()throws IOException{if(cancelled||Thread.currentThread().isInterrupted())throw new IOException("Transfer cancelled. Choose the same files and destination to resume.");}
    HttpsURLConnection open(String endpoint,String path,String method)throws Exception{
        check();URL url=new URL("https://"+link.host+":"+link.port+"/v1/"+endpoint+(path==null?"":"?path="+URLEncoder.encode(path,"UTF-8")));
        HttpsURLConnection c=(HttpsURLConnection)url.openConnection();c.setSSLSocketFactory(sockets);
        // Identity is the exact certificate pin conveyed by the pairing link, not a public DNS certificate.
        c.setHostnameVerifier((h,s)->h.equals(link.host));c.setInstanceFollowRedirects(false);c.setConnectTimeout(10000);c.setReadTimeout(120000);c.setRequestMethod(method);c.setRequestProperty("Authorization","Bearer "+link.token);active=c;return c;
    }
    void success(HttpsURLConnection c)throws Exception{
        int status=c.getResponseCode();if(status!=200){InputStream in=c.getErrorStream();String detail=in==null?"Request failed":new String(read(in,4096),"UTF-8");throw new IOException(detail);}
    }
    public byte[] request(String endpoint,String path,String method)throws Exception {
        HttpsURLConnection c=open(endpoint,path,method);try{success(c);return read(c.getInputStream(),64*1024*1024);}finally{active=null;}
    }
    public JSONObject info()throws Exception{return new JSONObject(new String(request("info",null,"GET"),"UTF-8"));}
    public JSONArray entries(String endpoint,String path)throws Exception{return new JSONArray(new String(request(endpoint,path,"GET"),"UTF-8"));}
    public JSONObject hash(String path)throws Exception{return new JSONObject(new String(request("hash",path,"GET"),"UTF-8"));}
    public void mkdir(String path)throws Exception{request("mkdir",path,"POST");}
    public void delete(String path)throws Exception{request("delete",path,"POST");}
    public static String hex(byte[] bytes){StringBuilder b=new StringBuilder();for(byte n:bytes)b.append(String.format(Locale.ROOT,"%02x",n&255));return b.toString();}
    public static String digest(File f)throws Exception {
        MessageDigest hash=MessageDigest.getInstance("SHA-256");try(InputStream in=new BufferedInputStream(new FileInputStream(f))){byte[] b=new byte[256*1024];int n;while((n=in.read(b))!=-1)hash.update(b,0,n);}return hex(hash.digest());
    }
    static byte[] read(InputStream in,int limit)throws IOException {
        try(InputStream source=in;ByteArrayOutputStream out=new ByteArrayOutputStream()){byte[] b=new byte[8192];int n;while((n=source.read(b))!=-1){if(out.size()+n>limit)throw new IOException("Response is too large");out.write(b,0,n);}return out.toByteArray();}
    }
    public void upload(File source,String path,Progress progress)throws Exception {
        if(Files.isSymbolicLink(source.toPath())||!source.isFile())throw new IOException("Select a regular file");
        long size=source.length(),modified=source.lastModified();String expected=digest(source);
        String id=hex(MessageDigest.getInstance("SHA-256").digest((link.pin+"\n"+path+"\n"+expected).getBytes("UTF-8")));
        HttpsURLConnection status=open("upload-status",path,"GET");recoveryHeaders(status,id,expected,size);success(status);
        long offset=new JSONObject(new String(read(status.getInputStream(),8192),"UTF-8")).getLong("offset");
        if(offset<0||offset>size)throw new IOException("Invalid recovery offset");if(progress!=null)progress.update(offset,size);
        HttpsURLConnection c=open("file",path,"PUT");recoveryHeaders(c,id,expected,size);c.setRequestProperty("X-Skiff-Offset",String.valueOf(offset));c.setDoOutput(true);c.setFixedLengthStreamingMode(size-offset);
        try(OutputStream out=c.getOutputStream();InputStream in=new BufferedInputStream(new FileInputStream(source))){long skip=offset;while(skip>0){long n=in.skip(skip);if(n==0)throw new EOFException();skip-=n;}byte[] b=new byte[256*1024];int n;long count=offset;while((n=in.read(b))!=-1){check();out.write(b,0,n);count+=n;if(progress!=null)progress.update(count,size);}}
        // A cancel during the last write must not wait for a response on a disconnected request.
        try{check();success(c);}finally{active=null;}
        if(size!=source.length()||modified!=source.lastModified()||!expected.equals(hash(path).getString("sha256")))throw new IOException("Verification failed or source changed: "+source.getName());
    }
    void recoveryHeaders(HttpsURLConnection c,String id,String hash,long size){c.setRequestProperty("X-Skiff-Transfer",id);c.setRequestProperty("X-Skiff-Sha256",hash);c.setRequestProperty("X-Skiff-Size",String.valueOf(size));}
    /** Partial content is staged alongside its destination and identified by source, peer pin and hash. */
    public void download(String source,File target,File state,Progress progress)throws Exception {
        JSONObject info=hash(source);long size=info.getLong("size");String expected=info.getString("sha256");
        String key=hex(MessageDigest.getInstance("SHA-256").digest((link.pin+"\n"+source+"\n"+target.getCanonicalPath()+"\n"+expected).getBytes("UTF-8")));
        Files.createDirectories(state.toPath());File journal=new File(state,key+".json");File partial=new File(target.getParentFile(),".skiff-"+key+".partial");
        if(target.exists())throw new IOException("Destination already exists: "+target.getName());
        boolean resume=journal.isFile();
        if(resume){JSONObject saved=new JSONObject(new String(Files.readAllBytes(journal.toPath()),"UTF-8"));if(!saved.getString("partial").equals(partial.getCanonicalPath()))throw new IOException("Invalid recovery journal");}
        else{if(partial.exists())throw new IOException("An unrelated partial file already exists");Files.createFile(partial.toPath());try{Files.write(journal.toPath(),new JSONObject().put("partial",partial.getCanonicalPath()).put("sha256",expected).toString().getBytes("UTF-8"),StandardOpenOption.CREATE_NEW);}catch(Exception e){partial.delete();throw e;}}
        if(Files.isSymbolicLink(partial.toPath())||!partial.isFile()||partial.length()>size)throw new IOException("Partial file cannot be resumed");
        long offset=partial.length();if(progress!=null)progress.update(offset,size);
        if(offset<size){HttpsURLConnection c=open("file",source,"GET");c.setRequestProperty("Range","bytes="+offset+"-");success(c);
            if(c.getContentLengthLong()!=size-offset)throw new IOException("Source size changed");
            try(InputStream in=c.getInputStream();OutputStream out=new BufferedOutputStream(new FileOutputStream(partial,true))){byte[] b=new byte[256*1024];long count=offset;int n;while((n=in.read(b))!=-1){check();out.write(b,0,n);count+=n;if(count>size)throw new IOException("Unexpected file length");if(progress!=null)progress.update(count,size);}if(count<size)throw new EOFException("Download interrupted; choose the same source and destination to resume.");}finally{active=null;}}
        check();if(partial.length()!=size||!digest(partial).equals(expected)){Files.deleteIfExists(partial.toPath());Files.deleteIfExists(journal.toPath());throw new IOException("Verification failed; retry to copy this file again. The destination was not published");}
        Files.move(partial.toPath(),target.toPath());Files.deleteIfExists(journal.toPath());
    }
    public static String name(String path){return path.substring(path.lastIndexOf('/')+1);}
    public static String child(String parent,String name)throws IOException{
        if(name.isEmpty()||name.equals(".")||name.equals("..")||name.contains("/")||name.contains("\\")||name.indexOf('\0')>=0)throw new IOException("Invalid file name");return parent.replaceAll("/+$","")+"/"+name;
    }
}
