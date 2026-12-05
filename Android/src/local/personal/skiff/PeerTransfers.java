package local.personal.skiff;
import java.io.*;
import java.nio.file.*;
import java.security.*;
import java.util.*;
import java.util.stream.*;
import org.json.*;
/**
 * Folder copies capture their destination and keep recovery ownership outside user folders.
 *
 * A job journal records every folder and file this job created. A resumed job re-checks those
 * records against the destination, repairs anything missing, replaces its own copies whose source
 * changed, and finally reconciles the whole destination tree against the current source: anything
 * missing fails the job, and items this job created that the source no longer has are removed.
 * Items the job did not create are never deleted.
 */
public final class PeerTransfers {
    final PeerClient client;final File state;
    public PeerTransfers(PeerClient c,File s){client=c;state=s;}
    String job(String direction,String source,String target)throws Exception{return PeerClient.hex(MessageDigest.getInstance("SHA-256").digest((client.link.pin+"\n"+direction+"\n"+source+"\n"+target).getBytes("UTF-8")));}
    File journal(String id)throws Exception{File dir=new File(state,"jobs");Files.createDirectories(dir.toPath());return new File(dir,id+".json");}
    JSONObject openJournal(File f)throws Exception{return f.isFile()?new JSONObject(new String(Files.readAllBytes(f.toPath()),"UTF-8")):new JSONObject().put("directories",new JSONArray()).put("files",new JSONObject());}
    void save(File f,JSONObject data)throws Exception{File tmp=File.createTempFile("journal-",".tmp",f.getParentFile());try{Files.write(tmp.toPath(),data.toString().getBytes("UTF-8"));Files.move(tmp.toPath(),f.toPath(),StandardCopyOption.REPLACE_EXISTING);}finally{tmp.delete();}}
    boolean contains(JSONArray a,String s)throws Exception{for(int i=0;i<a.length();i++)if(a.getString(i).equals(s))return true;return false;}
    boolean remoteExists(String path)throws Exception{return new String(client.request("exists",path,"GET"),"UTF-8").equals("EXISTS");}
    static String join(String base,String rel){return rel.isEmpty()?base:base+"/"+rel;}
    public boolean canStart(boolean upload,String source,String parent)throws Exception {
        if(upload){File file=new File(source);String target=PeerClient.child(parent,file.getName());if(journal(job("upload",file.getCanonicalPath(),target)).isFile())return true;return !remoteExists(target);}
        File target=new File(parent,PeerClient.name(source));return !target.exists()||journal(job("download",source,target.getCanonicalPath())).isFile();
    }

    public void upload(File source,String parent,PeerClient.Progress progress)throws Exception {
        if(Files.isSymbolicLink(source.toPath()))throw new IOException("Symbolic links are not copied");source=source.getCanonicalFile();if(!source.exists())throw new IOException("Source unavailable");String target=PeerClient.child(parent,source.getName());
        File journal=journal(job("upload",source.getPath(),target));boolean resuming=journal.isFile();JSONObject recovery=openJournal(journal);JSONArray directories=recovery.getJSONArray("directories");JSONObject files=recovery.getJSONObject("files");
        if(!resuming&&remoteExists(target))throw new IOException("Destination already exists: "+source.getName());
        save(journal,recovery);List<File> tree=new ArrayList<>();scan(source,tree);long total=0;for(File f:tree)if(f.isFile())total=Math.addExact(total,f.length());long copied=0;
        Map<String,Long> expected=new LinkedHashMap<>();
        for(File file:tree){client.check();String relative=source.toPath().relativize(file.toPath()).toString().replace(File.separatorChar,'/');String dest=join(target,relative);
            if(file.isDirectory()){
                expected.put(relative,-1L);
                if(!resuming){client.mkdir(dest);directories.put(dest);save(journal,recovery);continue;}
                // Resuming: trust the destination, not the journal. A recorded folder may have been removed.
                if(!remoteExists(dest))client.mkdir(dest);
                if(!contains(directories,dest)){directories.put(dest);save(journal,recovery);}
                continue;
            }
            String hash=PeerClient.digest(file);long size=file.length();expected.put(relative,size);
            if(files.has(dest)){
                String recorded=files.getString(dest);
                if(remoteExists(dest)){
                    if(!recorded.equals(client.hash(dest).getString("sha256")))throw new IOException("A copied file was changed at the destination; nothing was overwritten: "+dest);
                    if(hash.equals(recorded)){copied+=size;if(progress!=null)progress.update(copied,total);continue;}
                    // The source changed since this job copied it: replace this job's own copy.
                    client.delete(dest);
                }
                files.remove(dest);save(journal,recovery);
            }else if(remoteExists(dest)){
                // Only an upload that finished just before its journal entry was saved is adopted.
                if(!resuming||!hash.equals(client.hash(dest).getString("sha256")))throw new IOException("Destination already exists or changed: "+dest);
                files.put(dest,hash);save(journal,recovery);copied+=size;if(progress!=null)progress.update(copied,total);continue;
            }
            // Record ownership first: the server publishes atomically, so a later match proves this job wrote it.
            files.put(dest,hash);save(journal,recovery);
            long before=copied,all=total;client.upload(file,dest,(n,s)->{if(progress!=null)progress.update(before+n,all);});copied+=size;
        }
        client.check();
        JSONArray remote=client.entries("tree",target);if(remote.length()==0)throw new IOException("Destination unavailable after copy");
        String root=remote.getJSONObject(0).getString("path");Map<String,Long> actual=new HashMap<>();
        for(int i=0;i<remote.length();i++){JSONObject e=remote.getJSONObject(i);String path=e.getString("path");String rel=path.equals(root)?"":path.startsWith(root+"/")?path.substring(root.length()+1):null;if(rel==null)throw new IOException("Unexpected destination listing");actual.put(rel,e.getBoolean("directory")?-1L:e.getLong("size"));}
        List<String> stale=reconcile(expected,actual,rel->files.has(join(target,rel))||contains(directories,join(target,rel)));
        for(String rel:stale)client.delete(join(target,rel));
        Files.deleteIfExists(journal.toPath());if(progress!=null)progress.update(total,total);
    }

    public void download(String source,File parent,PeerClient.Progress progress)throws Exception {
        validateName(PeerClient.name(source));File target=new File(parent,PeerClient.name(source));File journal=journal(job("download",source,target.getCanonicalPath()));
        boolean resuming=journal.isFile();if(target.exists()&&!resuming)throw new IOException("Destination already exists: "+target.getName());
        JSONObject recovery=openJournal(journal);JSONArray directories=recovery.getJSONArray("directories");JSONObject files=recovery.getJSONObject("files");
        JSONArray tree=client.entries("tree",source);long total=0;boolean root=false;Map<String,Long> expected=new LinkedHashMap<>();
        // Validate the entire manifest before touching the destination.
        for(int i=0;i<tree.length();i++){JSONObject e=tree.getJSONObject(i);String path=e.getString("path");if(path.equals(source))root=true;else if(!path.startsWith(source+"/"))throw new IOException("Unsafe source manifest");String rel=path.equals(source)?"":path.substring(source.length()+1);for(String part:rel.split("/"))if(!part.isEmpty())validateName(part);boolean dir=e.getBoolean("directory");if(!dir)total=Math.addExact(total,e.getLong("size"));expected.put(rel,dir?-1L:e.getLong("size"));}
        if(!root)throw new IOException("Source unavailable");save(journal,recovery);long copied=0;
        // Copy in a stable order (parents before children) so a resumed job repeats the same sequence.
        List<JSONObject> ordered=new ArrayList<>();for(int i=0;i<tree.length();i++)ordered.add(tree.getJSONObject(i));ordered.sort(Comparator.comparing(o->o.optString("path")));
        for(JSONObject e:ordered){client.check();String path=e.getString("path"),rel=path.equals(source)?"":path.substring(source.length()+1);File dest=rel.isEmpty()?target:new File(target,rel);
            if(!dest.getCanonicalFile().toPath().startsWith(target.getCanonicalFile().toPath())||Files.isSymbolicLink(dest.toPath()))throw new IOException("Unsafe destination");
            if(e.getBoolean("directory")){
                if(!resuming||!dest.isDirectory())Files.createDirectory(dest.toPath());
                if(!contains(directories,dest.getPath())){directories.put(dest.getPath());save(journal,recovery);}
                continue;
            }
            long size=e.getLong("size");
            if(files.has(path)){
                String recorded=files.getString(path);
                if(dest.exists()){
                    String local=dest.isFile()?PeerClient.digest(dest):null,current=client.hash(path).getString("sha256");
                    // An empty record is a download that was published before its hash was saved.
                    if(recorded.isEmpty()&&current.equals(local)){files.put(path,local);save(journal,recovery);recorded=local;}
                    if(local==null||!recorded.equals(local))throw new IOException("A copied file was changed at the destination; nothing was overwritten: "+dest);
                    if(recorded.equals(current)&&dest.length()==size){copied+=size;if(progress!=null)progress.update(copied,total);continue;}
                    // The source changed since this job copied it: replace this job's own copy.
                    Files.delete(dest.toPath());
                }
                files.remove(path);save(journal,recovery);
            }else if(dest.exists()){
                String hash=client.hash(path).getString("sha256");if(!resuming||!dest.isFile()||dest.length()!=size||!hash.equals(PeerClient.digest(dest)))throw new IOException("Destination already exists or changed: "+dest);
                files.put(path,hash);save(journal,recovery);copied+=size;if(progress!=null)progress.update(copied,total);continue;
            }
            files.put(path,"");save(journal,recovery);
            long before=copied,all=total;client.download(path,dest,new File(state,"downloads"),(n,s)->{if(progress!=null)progress.update(before+n,all);});copied+=size;files.put(path,PeerClient.digest(dest));save(journal,recovery);
        }
        client.check();
        Map<String,Long> actual=new HashMap<>();Path base=target.toPath();List<Path> partials=new ArrayList<>();
        try(Stream<Path> walk=Files.walk(base)){for(Path p:(Iterable<Path>)walk::iterator){
            if(Files.isSymbolicLink(p))throw new IOException("Unexpected link in destination: "+p);
            if(PARTIAL.matcher(p.getFileName().toString()).matches()&&Files.isRegularFile(p)){partials.add(p);continue;}
            actual.put(base.relativize(p).toString().replace(File.separatorChar,'/'),Files.isDirectory(p)?-1L:Files.size(p));
        }}
        List<String> stale=reconcile(expected,actual,rel->files.has(join(source,rel))||contains(directories,(rel.isEmpty()?target:new File(target,rel)).getPath()));
        for(String rel:stale)deleteTree(new File(target,rel).toPath());
        // Staged bytes of files the source no longer has belong to this finished job.
        File stagedJournals=new File(state,"downloads");
        for(Path p:partials){if(!Files.exists(p))continue;String name=p.getFileName().toString();Files.deleteIfExists(new File(stagedJournals,name.substring(7,71)+".json").toPath());Files.deleteIfExists(p);}
        Files.deleteIfExists(journal.toPath());if(progress!=null)progress.update(total,total);
    }
    static final java.util.regex.Pattern PARTIAL=java.util.regex.Pattern.compile("\\.skiff-[0-9a-f]{64}\\.partial");
    interface Owned{boolean test(String rel)throws Exception;}
    /**
     * Compares the destination with the source manifest (relative path to size, -1 for folders).
     * Fails if anything expected is missing or different, or if the destination holds extra items
     * this job did not create. Returns the topmost extra items, all created by this job, to remove.
     */
    static List<String> reconcile(Map<String,Long> expected,Map<String,Long> actual,Owned owned)throws Exception{
        for(Map.Entry<String,Long> e:expected.entrySet()){Long found=actual.get(e.getKey());String name=e.getKey().isEmpty()?"the copied item":e.getKey();
            if(found==null)throw new IOException("Copy incomplete: "+name+" is missing at the destination. Try again to finish it.");
            if((found<0)!=(e.getValue()<0)||(e.getValue()>=0&&!found.equals(e.getValue())))throw new IOException("Copy incomplete: "+name+" does not match the source. Try again to finish it.");
        }
        List<String> extra=new ArrayList<>();for(String rel:actual.keySet())if(!expected.containsKey(rel))extra.add(rel);Collections.sort(extra);
        for(String rel:extra)if(!owned.test(rel))throw new IOException("The destination contains "+rel+", which Skiff did not copy. Nothing was deleted; move it aside and try again.");
        List<String> top=new ArrayList<>();for(String rel:extra){boolean covered=false;for(String t:top)if(rel.startsWith(t+"/"))covered=true;if(!covered)top.add(rel);}
        return top;
    }
    static void deleteTree(Path path)throws IOException{try(Stream<Path> walk=Files.walk(path)){for(Path p:(Iterable<Path>)walk.sorted(Comparator.reverseOrder())::iterator)Files.delete(p);}}
    public static void scan(File file,List<File> result)throws Exception{
        if(Files.isSymbolicLink(file.toPath()))throw new IOException("Symbolic links are not copied");result.add(file);if(file.isDirectory()){File[] children=file.listFiles();if(children==null)throw new IOException("Cannot read folder: "+file.getName());Arrays.sort(children,Comparator.comparing(File::getName));for(File child:children){if(child.getName().startsWith(".skiff-transfer-"))continue;scan(child,result);}}else if(!file.isFile())throw new IOException("Unsupported file: "+file.getName());
    }
    static void validateName(String name)throws IOException{
        PeerClient.child("/",name);if(System.getProperty("os.name").startsWith("Windows")){
            String stem=name.split("\\.",2)[0].toUpperCase(Locale.ROOT);
            if(name.matches(".*[<>:\"|?*\\x00-\\x1f].*")||name.endsWith(".")||name.endsWith(" ")||stem.matches("CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9]"))throw new IOException("This filename cannot be saved on Windows: "+name);
        }
    }
}
