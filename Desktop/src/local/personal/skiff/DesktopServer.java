package local.personal.skiff;
import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.security.*;
import java.util.*;
import javax.net.ssl.*;
public final class DesktopServer extends BridgeServer {
    volatile CodePairing.Host pairing;
    @Override void close(){CodePairing.Host active=pairing;if(active!=null)active.close();super.close();}
    DesktopServer(File root,String name,SSLContext tls,String pin,SharePermissions permissions)throws Exception{super(Arrays.asList(root.getCanonicalFile()),name,tls,pin,permissions);}
    @Override String platform(){return System.getProperty("os.name").startsWith("Windows")?"windows":"mac";}
    @Override String storageName(int index){return "Shared folder";}
    @Override File resolve(String path)throws Exception{
        if(path==null||(!path.equals("/sdcard")&&!path.startsWith("/sdcard/"))||path.indexOf('\0')>=0||path.contains("\\"))throw new IOException("Path outside shared folder");
        String relative=path.equals("/sdcard")?"":path.substring(8);
        for(String part:relative.split("/"))if(part.equals("..")||part.equals(".")||part.startsWith(".skiff-transfer-"))throw new IOException("Unsafe path");
        Path base=roots.get(0).toPath();Path candidate=base.resolve(relative).normalize();
        if(!candidate.startsWith(base))throw new IOException("Path outside shared folder");
        Path cursor=base;for(Path part:base.relativize(candidate)){cursor=cursor.resolve(part);if(Files.isSymbolicLink(cursor))throw new IOException("Symbolic links are not shared");}
        File f=candidate.toFile().getCanonicalFile();if(!f.toPath().startsWith(base))throw new IOException("Path outside shared folder");return f;
    }
    @Override String virtual(File f)throws Exception{
        Path base=roots.get(0).toPath(),path=f.getCanonicalFile().toPath();if(!path.startsWith(base))throw new IOException("Path outside shared folder");
        String rel=base.relativize(path).toString().replace(File.separatorChar,'/');return "/sdcard"+(rel.isEmpty()?"":"/"+rel);
    }
    static DesktopServer start(File folder,File state)throws Exception{
        return start(folder,state,SharePermissions.fullAccess());
    }
    static DesktopServer start(File folder,File state,SharePermissions permissions)throws Exception{
        if(!folder.isDirectory()||!folder.canRead())throw new IOException("Choose a readable folder");Files.createDirectories(state.toPath());restrict(state);
        File keys=new File(state,"device.p12"),passwordFile=new File(state,"key-password");
        if(!keys.isFile()){
            String password=PeerClient.hex(random(32));Files.write(passwordFile.toPath(),password.getBytes("UTF-8"));restrict(passwordFile);
            String keytool=new File(System.getProperty("java.home"),"bin/keytool"+(System.getProperty("os.name").startsWith("Windows")?".exe":"")).getPath();
            Process p=new ProcessBuilder(keytool,"-genkeypair","-alias","skiff","-keyalg","EC","-groupname","secp256r1","-validity","3650","-dname","CN=Skiff","-keystore",keys.getPath(),"-storetype","PKCS12","-storepass:file",passwordFile.getPath(),"-keypass:file",passwordFile.getPath()).redirectErrorStream(true).start();
            byte[] output=p.getInputStream().readAllBytes();if(p.waitFor()!=0)throw new IOException("Could not create device identity");restrict(keys);
        }
        char[] password=new String(Files.readAllBytes(passwordFile.toPath()),"UTF-8").toCharArray();KeyStore ks=KeyStore.getInstance("PKCS12");try(InputStream in=new FileInputStream(keys)){ks.load(in,password);}
        KeyManagerFactory km=KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());km.init(ks,password);Arrays.fill(password,'\0');
        SSLContext tls=SSLContext.getInstance("TLS");tls.init(km.getKeyManagers(),null,new SecureRandom());
        String pin=PeerClient.hex(MessageDigest.getInstance("SHA-256").digest(ks.getCertificate("skiff").getEncoded()));
        return new DesktopServer(folder,InetAddress.getLocalHost().getHostName(),tls,pin,permissions);
    }
    static void restrict(File f){try{Files.setPosixFilePermissions(f.toPath(),java.nio.file.attribute.PosixFilePermissions.fromString(f.isDirectory()?"rwx------":"rw-------"));}catch(UnsupportedOperationException|IOException ignored){}}
    static byte[] random(int n){byte[] b=new byte[n];new SecureRandom().nextBytes(b);return b;}
    static List<String> addresses()throws Exception{
        List<String> result=new ArrayList<>();for(NetworkInterface net:Collections.list(NetworkInterface.getNetworkInterfaces()))if(net.isUp())for(InetAddress a:Collections.list(net.getInetAddresses()))if(a instanceof Inet4Address&&!a.isLoopbackAddress()&&PeerLink.local(a.getHostAddress()))result.add(a.getHostAddress());return result;
    }
    String invitation(String host){return "skiff://pair?host="+host+"&port="+port+"&token="+token+"&pin="+pin;}
}
