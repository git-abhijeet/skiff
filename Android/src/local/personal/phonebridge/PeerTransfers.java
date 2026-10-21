package local.personal.phonebridge;
import java.io.*;
import java.nio.file.*;
import java.security.*;
import java.util.*;
import org.json.*;
/** Folder copies capture their destination and keep recovery ownership outside user folders. */
public final class PeerTransfers {
    final PeerClient client;final File state;
    public PeerTransfers(PeerClient c,File s){client=c;state=s;}
    String job(String direction,String source,String target)throws Exception{return PeerClient.hex(MessageDigest.getInstance("SHA-256").digest((client.link.pin+"\n"+direction+"\n"+source+"\n"+target).getBytes("UTF-8")));}
    File journal(String id)throws Exception{File dir=new File(state,"jobs");Files.createDirectories(dir.toPath());return new File(dir,id+".json");}
    JSONObject openJournal(File f)throws Exception{return f.isFile()?new JSONObject(new String(Files.readAllBytes(f.toPath()),"UTF-8")):new JSONObject().put("directories",new JSONArray()).put("files",new JSONObject());}
    void save(File f,JSONObject data)throws Exception{File tmp=File.createTempFile("journal-",".tmp",f.getParentFile());try{Files.write(tmp.toPath(),data.toString().getBytes("UTF-8"));Files.move(tmp.toPath(),f.toPath(),StandardCopyOption.REPLACE_EXISTING);}finally{tmp.delete();}}
    boolean contains(JSONArray a,String s)throws Exception{for(int i=0;i<a.length();i++)if(a.getString(i).equals(s))return true;return false;}
    public boolean canStart(boolean upload,String source,String parent)throws Exception {
        if(upload){File file=new File(source);String target=PeerClient.child(parent,file.getName());if(journal(job("upload",file.getCanonicalPath(),target)).isFile())return true;return !new String(client.request("exists",target,"GET"),"UTF-8").equals("EXISTS");}
        File target=new File(parent,PeerClient.name(source));return !target.exists()||journal(job("download",source,target.getCanonicalPath())).isFile();
    }
    public void upload(File source,String parent,PeerClient.Progress progress)throws Exception {
        if(Files.isSymbolicLink(source.toPath()))throw new IOException("Symbolic links are not copied");source=source.getCanonicalFile();if(!source.exists())throw new IOException("Source unavailable");String target=PeerClient.child(parent,source.getName());
        File journal=journal(job("upload",source.getPath(),target));boolean resuming=journal.isFile();JSONObject recovery=openJournal(journal);JSONArray directories=recovery.getJSONArray("directories");JSONObject files=recovery.getJSONObject("files");
        if(!resuming&&new String(client.request("exists",target,"GET"),"UTF-8").equals("EXISTS"))throw new IOException("Destination already exists: "+source.getName());
        save(journal,recovery);List<File> tree=new ArrayList<>();scan(source,tree);long total=0;for(File f:tree)if(f.isFile())total=Math.addExact(total,f.length());long copied=0;
        for(File file:tree){client.check();String relative=source.toPath().relativize(file.toPath()).toString().replace(File.separatorChar,'/');String dest=target+(relative.isEmpty()?"":"/"+relative);
            if(file.isDirectory()){
                if(!contains(directories,dest)){client.mkdir(dest);directories.put(dest);save(journal,recovery);}continue;
            }
            String hash=PeerClient.digest(file);long size=file.length();
            if(files.has(dest)){if(!hash.equals(files.getString(dest))||!hash.equals(client.hash(dest).getString("sha256")))throw new IOException("Previously copied file changed: "+dest);copied+=size;if(progress!=null)progress.update(copied,total);continue;}
            if(new String(client.request("exists",dest,"GET"),"UTF-8").equals("EXISTS")){
                if(!resuming||!hash.equals(client.hash(dest).getString("sha256")))throw new IOException("Destination already exists or changed: "+dest);
                files.put(dest,hash);save(journal,recovery);copied+=size;if(progress!=null)progress.update(copied,total);continue;
            }
            long before=copied,all=total;client.upload(file,dest,(n,s)->{if(progress!=null)progress.update(before+n,all);});copied+=size;files.put(dest,hash);save(journal,recovery);
        }
        Files.deleteIfExists(journal.toPath());if(progress!=null)progress.update(total,total);
    }
    public void download(String source,File parent,PeerClient.Progress progress)throws Exception {
        validateName(PeerClient.name(source));File target=new File(parent,PeerClient.name(source));File journal=journal(job("download",source,target.getCanonicalPath()));
        boolean resuming=journal.isFile();if(target.exists()&&!resuming)throw new IOException("Destination already exists: "+target.getName());
        JSONObject recovery=openJournal(journal);JSONArray directories=recovery.getJSONArray("directories");JSONObject files=recovery.getJSONObject("files");
        JSONArray tree=client.entries("tree",source);long total=0;boolean root=false;
        // Validate the entire manifest before touching the destination.
        for(int i=0;i<tree.length();i++){JSONObject e=tree.getJSONObject(i);String path=e.getString("path");if(path.equals(source))root=true;else if(!path.startsWith(source+"/"))throw new IOException("Unsafe source manifest");String rel=path.equals(source)?"":path.substring(source.length()+1);for(String part:rel.split("/"))if(!part.isEmpty())validateName(part);if(!e.getBoolean("directory"))total=Math.addExact(total,e.getLong("size"));}
        if(!root)throw new IOException("Source unavailable");save(journal,recovery);long copied=0;
        for(int i=0;i<tree.length();i++){client.check();JSONObject e=tree.getJSONObject(i);String path=e.getString("path"),rel=path.equals(source)?"":path.substring(source.length()+1);File dest=rel.isEmpty()?target:new File(target,rel);
            if(!dest.getCanonicalFile().toPath().startsWith(target.getCanonicalFile().toPath())||Files.isSymbolicLink(dest.toPath()))throw new IOException("Unsafe destination");
            if(e.getBoolean("directory")){if(!contains(directories,dest.getPath())){Files.createDirectory(dest.toPath());directories.put(dest.getPath());save(journal,recovery);}continue;}
            long size=e.getLong("size");if(files.has(path)){String hash=client.hash(path).getString("sha256");if(!dest.isFile()||dest.length()!=size||!hash.equals(files.getString(path))||!hash.equals(PeerClient.digest(dest)))throw new IOException("Previously copied file changed: "+path);copied+=size;if(progress!=null)progress.update(copied,total);continue;}
            if(dest.exists()){
                String hash=client.hash(path).getString("sha256");if(!resuming||!dest.isFile()||dest.length()!=size||!hash.equals(PeerClient.digest(dest)))throw new IOException("Destination already exists or changed: "+dest);
                files.put(path,hash);save(journal,recovery);copied+=size;if(progress!=null)progress.update(copied,total);continue;
            }
            long before=copied,all=total;client.download(path,dest,new File(state,"downloads"),(n,s)->{if(progress!=null)progress.update(before+n,all);});copied+=size;files.put(path,PeerClient.digest(dest));save(journal,recovery);
        }
        Files.deleteIfExists(journal.toPath());if(progress!=null)progress.update(total,total);
    }
    public static void scan(File file,List<File> result)throws Exception{
        if(Files.isSymbolicLink(file.toPath()))throw new IOException("Symbolic links are not copied");result.add(file);if(file.isDirectory()){File[] children=file.listFiles();if(children==null)throw new IOException("Cannot read folder: "+file.getName());Arrays.sort(children,Comparator.comparing(File::getName));for(File child:children){if(child.getName().startsWith(".phonebridge-transfer-"))continue;scan(child,result);}}else if(!file.isFile())throw new IOException("Unsupported file: "+file.getName());
    }
    static void validateName(String name)throws IOException{
        PeerClient.child("/",name);if(System.getProperty("os.name").startsWith("Windows")){
            String stem=name.split("\\.",2)[0].toUpperCase(Locale.ROOT);
            if(name.matches(".*[<>:\"|?*\\x00-\\x1f].*")||name.endsWith(".")||name.endsWith(" ")||stem.matches("CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9]"))throw new IOException("This filename cannot be saved on Windows: "+name);
        }
    }
}
