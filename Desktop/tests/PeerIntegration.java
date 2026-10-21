package local.personal.phonebridge;
import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.util.*;
import org.json.*;
/** Runs against real sockets and isolated disposable directories, never user files. */
public final class PeerIntegration {
    static int assertions=0;
    static void require(boolean truth,String message){assertions++;if(!truth)throw new AssertionError(message);}
    interface Throwing {void run()throws Exception;}
    static void rejects(Throwing f,String message)throws Exception{try{f.run();throw new AssertionError(message);}catch(AssertionError e){throw e;}catch(Exception expected){assertions++;}}
    public static void main(String[] args)throws Exception{
        File base=Files.createTempDirectory("phonebridge-peer-tests-").toFile();File shared=new File(base,"shared"),identity=new File(base,"identity"),state=new File(base,"state"),source=new File(base,"uploads"),downloads=new File(base,"downloads");shared.mkdir();source.mkdir();downloads.mkdir();
        DesktopServer server=DesktopServer.start(shared,identity);String link=server.invitation("127.0.0.1");
        try(PeerClient client=new PeerClient(link)){
            JSONObject info=client.info();require(info.getString("platform").equals("mac"),"Platform metadata");require(info.getJSONArray("capabilities").toString().contains("resume-upload"),"Capabilities");
            rejects(()->new PeerLink(link.replace("127.0.0.1","8.8.8.8")),"Public host accepted");new PeerLink(link.replace("127.0.0.1","169.254.1.2"));
            try(PeerClient wrong=new PeerClient(link.replace(server.pin,String.join("",Collections.nCopies(64,"0"))))){rejects(wrong::info,"Wrong TLS pin accepted");}
            try(PeerClient wrong=new PeerClient(link.replace(server.token,String.join("",Collections.nCopies(64,"f"))))){rejects(wrong::info,"Wrong bearer accepted");}
            client.mkdir("/sdcard/Friend's photos 📷");require(new File(shared,"Friend's photos 📷").isDirectory(),"Unicode folder");rejects(()->client.mkdir("/sdcard/Friend's photos 📷"),"Existing folder replaced");
            rejects(()->client.request("list","/sdcard/../identity","GET"),"Traversal accepted");rejects(()->client.request("list",identity.getPath(),"GET"),"Outside root accepted");
            File outside=new File(base,"private.txt");Files.writeString(outside.toPath(),"secret");Files.createSymbolicLink(new File(shared,"link").toPath(),outside.toPath());rejects(()->client.request("file","/sdcard/link","GET"),"Symlink escaped");Files.delete(new File(shared,"link").toPath());
            File folder=new File(source,"Mixed photos 📷");new File(folder,"empty").mkdirs();new File(folder,"nested").mkdir();Files.write(new File(folder,"nested/photo.jpg").toPath(),new byte[500000]);Files.writeString(new File(folder,".hidden").toPath(),"hidden");Files.createFile(new File(folder,"zero.bin").toPath());
            PeerTransfers transfers=new PeerTransfers(client,state);long[] progress={-1,0};transfers.upload(folder,"/sdcard",(n,total)->{progress[0]=n;progress[1]=total;});require(progress[0]==progress[1]&&progress[0]>0,"Upload progress");
            require(new File(shared,"Mixed photos 📷/empty").isDirectory(),"Empty dir uploaded");require(PeerClient.digest(new File(folder,"nested/photo.jpg")).equals(PeerClient.digest(new File(shared,"Mixed photos 📷/nested/photo.jpg"))),"Upload checksum");
            rejects(()->transfers.upload(folder,"/sdcard",null),"Existing folder overwritten");transfers.download("/sdcard/Mixed photos 📷",downloads,null);require(new File(downloads,"Mixed photos 📷/.hidden").isFile(),"Hidden file copied");require(new File(downloads,"Mixed photos 📷/zero.bin").length()==0,"Empty file copied");rejects(()->transfers.download("/sdcard/Mixed photos 📷",downloads,null),"Existing download overwritten");
            File large=new File(source,"large.bin");byte[] bytes=new byte[12*1024*1024];new Random(42).nextBytes(bytes);Files.write(large.toPath(),bytes);
            try(PeerClient interrupted=new PeerClient(link)){rejects(()->interrupted.upload(large,"/sdcard/large.bin",(n,total)->{if(n>512*1024)interrupted.cancel();}),"Upload not interrupted");}
            require(!new File(shared,"large.bin").exists(),"Partial upload published");
            JSONArray list=client.entries("list","/sdcard");require(!list.toString().contains(".phonebridge-transfer-"),"Partial metadata exposed");
            long[] resumed={-1};client.upload(large,"/sdcard/large.bin",(n,total)->{if(resumed[0]<0)resumed[0]=n;});require(resumed[0]>0,"Upload restarted instead of resumed");require(PeerClient.digest(large).equals(PeerClient.digest(new File(shared,"large.bin"))),"Resumed upload checksum");
            javax.net.ssl.HttpsURLConnection bad=client.open("file","/sdcard/bad.bin","PUT");client.recoveryHeaders(bad,String.join("",Collections.nCopies(64,"c")),String.join("",Collections.nCopies(64,"0")),1);bad.setRequestProperty("X-PhoneBridge-Offset","0");bad.setDoOutput(true);bad.setFixedLengthStreamingMode(1);try(OutputStream out=bad.getOutputStream()){out.write(7);}rejects(()->client.success(bad),"Bad content checksum accepted");require(!new File(shared,"bad.bin").exists(),"Bad checksum content published");
            File target=new File(downloads,"large.bin");try(PeerClient interrupted=new PeerClient(link)){rejects(()->interrupted.download("/sdcard/large.bin",target,new File(state,"partial"),(n,total)->{if(n>512*1024)interrupted.cancel();}),"Download not interrupted");}
            require(!target.exists(),"Partial download published");resumed[0]=-1;client.download("/sdcard/large.bin",target,new File(state,"partial"),(n,total)->{if(resumed[0]<0)resumed[0]=n;});require(resumed[0]>0,"Download restarted");require(PeerClient.digest(target).equals(PeerClient.digest(large)),"Resumed download checksum");
            client.delete("/sdcard/Friend's photos 📷");rejects(()->client.delete("/sdcard"),"Root deletion accepted");
            String old=System.getProperty("os.name");System.setProperty("os.name","Windows 11");try{rejects(()->PeerTransfers.validateName("CON.txt"),"Windows reserved name accepted");rejects(()->PeerTransfers.validateName("image:1.jpg"),"Windows illegal name accepted");PeerTransfers.validateName("photos 📷.jpg");}finally{System.setProperty("os.name",old);}
            // A dropped folder keeps ownership for retry; only finished files are skipped after verifying both copies.
            File batch=new File(source,"Recover folder");batch.mkdir();Files.writeString(new File(batch,"a.txt").toPath(),"first");Files.write(new File(batch,"b.bin").toPath(),bytes);
            try(PeerClient interrupted=new PeerClient(link)){rejects(()->new PeerTransfers(interrupted,state).upload(batch,"/sdcard",(n,total)->{if(n>1024*1024)interrupted.cancel();}),"Folder copy not interrupted");}
            require(transfers.canStart(true,batch.getPath(),"/sdcard"),"Recovery preflight refused");transfers.upload(batch,"/sdcard",null);require(PeerClient.digest(new File(batch,"b.bin")).equals(PeerClient.digest(new File(shared,"Recover folder/b.bin"))),"Folder recovery checksum");
        }finally{server.close();}
        DesktopServer restarted=DesktopServer.start(shared,identity);try{require(restarted.pin.equals(server.pin),"Device identity changed after restart");require(!restarted.token.equals(server.token),"Bearer was reused after restart");}finally{restarted.close();}
        File restrictedRoot=new File(base,"restricted"),restrictedIdentity=new File(base,"restricted-identity");restrictedRoot.mkdir();
        File protectedFile=new File(restrictedRoot,"keep.txt");Files.writeString(protectedFile.toPath(),"keep");
        DesktopServer restricted=DesktopServer.start(restrictedRoot,restrictedIdentity,new SharePermissions(true,false,false));
        try(PeerClient client=new PeerClient(restricted.invitation("127.0.0.1"))){
            JSONObject info=client.info();require(info.getJSONArray("permissions").toString().equals("[\"read\"]"),"Read-only permissions not advertised");
            require(client.entries("list","/sdcard").length()==1,"Read-only browsing failed");
            rejects(()->client.mkdir("/sdcard/new-folder"),"Read-only share accepted mkdir");
            rejects(()->client.delete("/sdcard/keep.txt"),"Delete-disabled share accepted deletion");
            rejects(()->new PeerTransfers(client,new File(base,"restricted-recovery")).upload(new File(source,"large.bin"),"/sdcard",null),"Read-only share accepted upload");
            require(protectedFile.isFile(),"Restricted operation changed shared content");
        }finally{restricted.close();}
        File noDeleteRoot=new File(base,"no-delete"),noDeleteIdentity=new File(base,"no-delete-identity");noDeleteRoot.mkdir();
        DesktopServer noDelete=DesktopServer.start(noDeleteRoot,noDeleteIdentity,new SharePermissions(true,true,false));
        try(PeerClient client=new PeerClient(noDelete.invitation("127.0.0.1"))){
            JSONObject info=client.info();require(info.getJSONArray("permissions").toString().equals("[\"read\",\"write\"]"),"Write permissions not advertised");
            client.mkdir("/sdcard/writable");require(new File(noDeleteRoot,"writable").isDirectory(),"Write-enabled share refused mkdir");
            rejects(()->client.delete("/sdcard/writable"),"Delete-disabled writable share accepted deletion");
            require(new File(noDeleteRoot,"writable").isDirectory(),"Rejected deletion changed shared content");
        }finally{noDelete.close();}
        // Two independent computers can exchange folders in both directions.
        File second=new File(base,"second-computer"),secondIdentity=new File(base,"second-identity"),firstRecovery=new File(base,"first-recovery"),secondRecovery=new File(base,"second-recovery");second.mkdir();
        Files.writeString(new File(shared,"from-first.txt").toPath(),"first computer");
        Files.writeString(new File(second,"from-second.txt").toPath(),"second computer");
        DesktopServer firstPeer=DesktopServer.start(shared,identity),secondPeer=DesktopServer.start(second,secondIdentity);
        String firstLink=firstPeer.invitation("127.0.0.1"),secondLink=secondPeer.invitation("127.0.0.1");
        try(PeerClient toFirst=new PeerClient(firstLink);PeerClient toSecond=new PeerClient(secondLink)){
            require(!firstPeer.pin.equals(secondPeer.pin),"Independent peers share an identity");
            require(!firstPeer.token.equals(secondPeer.token),"Independent peers share a session token");
            new PeerTransfers(toSecond,secondRecovery).upload(new File(shared,"from-first.txt"),"/sdcard",null);
            new PeerTransfers(toFirst,firstRecovery).upload(new File(second,"from-second.txt"),"/sdcard",null);
            require(PeerClient.digest(new File(shared,"from-first.txt")).equals(PeerClient.digest(new File(second,"from-first.txt"))),"First-to-second copy mismatch");
            require(PeerClient.digest(new File(second,"from-second.txt")).equals(PeerClient.digest(new File(shared,"from-second.txt"))),"Second-to-first copy mismatch");
        }finally{firstPeer.close();secondPeer.close();}
        try(PeerClient expired=new PeerClient(firstLink)){rejects(expired::info,"Stopped first peer still reachable");}
        try(PeerClient expired=new PeerClient(secondLink)){rejects(expired::info,"Stopped second peer still reachable");}
        TransferQueue<String> queue=new TransferQueue<>();queue.add("first");queue.add("second");
        require(queue.poll().equals("first"),"Transfer queue order changed");queue.pauseAndRequeue("first");
        require(queue.isPaused()&&queue.poll()==null,"Paused transfer queue advanced");
        queue.resume();require(queue.poll().equals("first")&&queue.poll().equals("second"),"Resumed transfer queue order changed");
        queue.clear();require(queue.isEmpty()&&!queue.isPaused(),"Cleared transfer queue retained state");
        System.out.println("PASS "+assertions+" assertions: pinned TLS, scoped storage, cross-platform names, folder copies, cancellation, verified byte-range recovery and stable device identity");
        try(java.util.stream.Stream<Path> paths=Files.walk(base.toPath())){paths.sorted(Comparator.reverseOrder()).forEach(p->{try{Files.deleteIfExists(p);}catch(IOException e){throw new java.io.UncheckedIOException(e);}});}
    }
}
