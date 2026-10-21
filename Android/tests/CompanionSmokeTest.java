package local.personal.phonebridge;
import android.app.*;
import android.content.*;
import android.os.*;
import java.io.*;
public class CompanionSmokeTest extends Instrumentation {
 Bundle arguments;
 @Override public void onCreate(Bundle args){super.onCreate(args);arguments=args;start();}
 @Override public void onStart(){
  new Thread(() -> {
   BridgeServer server=null;
   File permissionFixture=null;
   File fixtureFolder=null;
   File pairingFile=null;
   int resultCode=Activity.RESULT_OK;
   Bundle result=new Bundle();
   try {
    MainActivity activity=(MainActivity)startActivitySync(new Intent(getTargetContext(),MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    BridgeService.start(activity,true,false);
    BridgeService.State serviceState=null;
    for(int i=0;i<100;i++){serviceState=BridgeService.snapshot();if(serviceState.sharing&&!serviceState.links.isEmpty())break;Thread.sleep(50);}
    if(serviceState==null||!serviceState.sharing||serviceState.links.isEmpty())throw new IOException("Foreground sharing service did not become ready");
    String serviceLink=serviceState.links.get(0);
    runOnMainSync(activity::finish);
    Thread.sleep(200);
    if(!BridgeService.snapshot().sharing)throw new IOException("Sharing stopped when its activity was destroyed");
    try(PeerClient serviceClient=new PeerClient(serviceLink)){
        org.json.JSONArray permissions=serviceClient.info().getJSONArray("permissions");
        if(!permissions.toString().contains("write")||permissions.toString().contains("delete"))throw new IOException("Foreground service permissions were not enforced");
        String name="PhoneBridge-permission-"+java.util.UUID.randomUUID();
        permissionFixture=new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),name);
        String path="/sdcard/Download/"+name;
        serviceClient.mkdir(path);
        if(!permissionFixture.isDirectory())throw new IOException("Write-enabled service refused folder creation");
        boolean deleteRejected=false;try{serviceClient.delete(path);}catch(IOException expected){deleteRejected=true;}
        if(!deleteRejected||!permissionFixture.isDirectory())throw new IOException("Delete-disabled service changed shared content");
    }
    if(!permissionFixture.delete())throw new IOException("Could not remove permission fixture");
    permissionFixture=null;
    BridgeService.stop(getTargetContext());
    for(int i=0;i<100&&BridgeService.snapshot().sharing;i++)Thread.sleep(50);
    if(BridgeService.snapshot().sharing)throw new IOException("Foreground sharing service did not stop");
    boolean expiredRejected=false;try(PeerClient expired=new PeerClient(serviceLink)){expired.info();}catch(IOException expected){expiredRejected=true;}
    if(!expiredRejected)throw new IOException("Stopped sharing link remained valid");
    server=MainActivity.createServer(activity);
    String fixtureId=java.util.UUID.randomUUID().toString();
    File folder=new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),"PhoneBridge-test-"+fixtureId);
    fixtureFolder=folder;
    if(!folder.mkdir())throw new IOException("Could not create isolated Android fixture");
    try(FileOutputStream out=new FileOutputStream(new File(folder,"photo.jpg"))){out.write(new byte[]{1,2,3,4,5});}
    for(int i=0;i<100;i++)try(FileOutputStream out=new FileOutputStream(new File(folder,"small-"+i+".bin"))){byte[] data=new byte[4096];java.util.Arrays.fill(data,(byte)i);out.write(data);}
    File link=new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),"PhoneBridge-test-pairing-"+fixtureId+".txt");
    pairingFile=link;
    try(FileOutputStream out=new FileOutputStream(link)){out.write(("phonebridge://pair?host=127.0.0.1&port="+server.port+"&token="+server.token+"&pin="+server.pin).getBytes("UTF-8"));}
    if(arguments!=null&&arguments.getString("desktop")!=null){
        String desktop=arguments.getString("desktop");File received=new File(folder,"peer-"+java.util.UUID.randomUUID());received.mkdir();
        try(PeerClient client=new PeerClient(desktop)){
            if(!client.info().getString("platform").equals("mac"))throw new IOException("Desktop platform mismatch");
            PeerTransfers transfer=new PeerTransfers(client,new File(activity.getFilesDir(),"smoke-recovery"));
            transfer.download("/sdcard/desktop-fixture",received,null);
            File copy=new File(received,"desktop-fixture/photo.txt");if(!copy.isFile()||!new String(java.nio.file.Files.readAllBytes(copy.toPath()),"UTF-8").equals("desktop to Android"))throw new IOException("Android receive verification failed");
            transfer.upload(new File(folder,"photo.jpg"),"/sdcard",null);
            RemoteFilesActivity browser=(RemoteFilesActivity)startActivitySync(new Intent(getTargetContext(),RemoteFilesActivity.class).putExtra("peer",desktop).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            runOnMainSync(()->browser.finish());
        }
        result.putString("result","Android received and sent verified files with the desktop; Android peer browser opened");
    }else{
        File stop=new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),"PhoneBridge-emulator-stop");
        for(int i=0;i<600&&!stop.exists();i++)Thread.sleep(1000);
        result.putString("result","Android keystore TLS server smoke check completed");
    }
   }catch(Exception e){resultCode=Activity.RESULT_CANCELED;result.putString("error",e.toString());}
   finally{
    boolean cleaned=permissionFixture==null||!permissionFixture.exists()||permissionFixture.delete();
    if(server!=null)server.close();
    cleaned&=pairingFile==null||!pairingFile.exists()||pairingFile.delete();
    cleaned&=fixtureFolder==null||!fixtureFolder.exists()||deleteTree(fixtureFolder);
    if(!cleaned){resultCode=Activity.RESULT_CANCELED;result.putString("error","Could not remove every isolated Android test fixture");}
   }
   finish(resultCode,result);
  }).start();
 }
 static boolean deleteTree(File file){
  boolean removed=true;
  File[] children=file.listFiles();
  if(children!=null)for(File child:children)removed&=deleteTree(child);
  return file.delete()&&removed;
 }
}
