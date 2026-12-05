package local.personal.skiff;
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
    waitForIdleSync();
    boolean permissionDenied=arguments!=null&&"true".equals(arguments.getString("permissionDenied"));
    verifyOnMain(()->{
        if(activity.links.getVisibility()!=android.view.View.GONE)throw new AssertionError("Private pairing link was visible before sharing");
        if(activity.allowDelete.isChecked())throw new AssertionError("Permanent deletion must be off by default");
        if(permissionDenied){
            if(Environment.isExternalStorageManager()||activity.requireFileAccess())throw new AssertionError("File access gate was bypassed");
            if(activity.fileAccessCard.getVisibility()!=android.view.View.VISIBLE)throw new AssertionError("File access setup card is missing");
            activity.startSharing();
            if(BridgeService.snapshot().sharing)throw new AssertionError("Sharing started without file access");
        }else if(activity.fileAccessCard.getVisibility()!=android.view.View.GONE)throw new AssertionError("Completed setup was still shown");
    });
    capture("homePreview");
    if(permissionDenied){
        runOnMainSync(activity::finish);
        result.putString("result","Android file-access gating verified");
    }else{
    BridgeService.start(activity,true,false);
    BridgeService.State serviceState=null;
    for(int i=0;i<100;i++){serviceState=BridgeService.snapshot();if(serviceState.sharing&&!serviceState.links.isEmpty())break;Thread.sleep(50);}
    if(serviceState==null||!serviceState.sharing||serviceState.links.isEmpty())throw new IOException("Foreground sharing service did not become ready");
    verifyOnMain(()->{
        activity.applySharingState(BridgeService.snapshot());
        if(activity.links.getVisibility()!=android.view.View.GONE)throw new AssertionError("Private pairing link was revealed automatically");
        if(activity.allowWrite.isEnabled()||activity.allowDelete.isEnabled())throw new AssertionError("Active sharing permissions remained editable");
    });
    String serviceLink=serviceState.links.get(0);
    runOnMainSync(activity::finish);
    Thread.sleep(200);
    if(!BridgeService.snapshot().sharing)throw new IOException("Sharing stopped when its activity was destroyed");
    try(PeerClient serviceClient=new PeerClient(serviceLink)){
        org.json.JSONArray permissions=serviceClient.info().getJSONArray("permissions");
        if(!permissions.toString().contains("write")||permissions.toString().contains("delete"))throw new IOException("Foreground service permissions were not enforced");
        String name="Skiff-permission-"+java.util.UUID.randomUUID();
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
    File folder=new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),"Skiff-test-"+fixtureId);
    fixtureFolder=folder;
    if(!folder.mkdir())throw new IOException("Could not create isolated Android fixture");
    try(FileOutputStream out=new FileOutputStream(new File(folder,"photo.jpg"))){out.write(new byte[]{1,2,3,4,5});}
    for(int i=0;i<100;i++)try(FileOutputStream out=new FileOutputStream(new File(folder,"small-"+i+".bin"))){byte[] data=new byte[4096];java.util.Arrays.fill(data,(byte)i);out.write(data);}
    File link=new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),"Skiff-test-pairing-"+fixtureId+".txt");
    pairingFile=link;
    try(FileOutputStream out=new FileOutputStream(link)){out.write(("skiff://pair?host=127.0.0.1&port="+server.port+"&token="+server.token+"&pin="+server.pin).getBytes("UTF-8"));}
    if(arguments!=null&&arguments.getString("desktop")!=null){
        String desktop=arguments.getString("desktop");File received=new File(folder,"peer-"+java.util.UUID.randomUUID());received.mkdir();
        try(PeerClient client=new PeerClient(desktop)){
            if(!client.info().getString("platform").equals("mac"))throw new IOException("Desktop platform mismatch");
            PeerTransfers transfer=new PeerTransfers(client,new File(activity.getFilesDir(),"smoke-recovery"));
            transfer.download("/sdcard/desktop-fixture",received,null);
            File copy=new File(received,"desktop-fixture/photo.txt");if(!copy.isFile()||!new String(java.nio.file.Files.readAllBytes(copy.toPath()),"UTF-8").equals("desktop to Android"))throw new IOException("Android receive verification failed");
            transfer.upload(new File(folder,"photo.jpg"),"/sdcard",null);
            RemoteFilesActivity browser=(RemoteFilesActivity)startActivitySync(new Intent(getTargetContext(),RemoteFilesActivity.class).putExtra("peer",desktop).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            verifyOnMain(()->{
                if(browser.local.panel.getVisibility()!=android.view.View.VISIBLE||browser.remote.panel.getVisibility()!=android.view.View.GONE)throw new AssertionError("Send tab did not show one full-width pane");
                browser.local.path=folder.getPath();browser.local.root=folder.getPath();browser.remote.path="/sdcard/desktop-fixture";
                browser.local.refresh();browser.remote.refresh();
            });
            await(()->browser.peerWrite&&browser.local.items.size()>=101&&browser.remote.items.size()==1,"File-browser contents did not load");
            verifyOnMain(()->{
                select(browser.local,"photo.jpg");
                if(!browser.local.copyButton.isEnabled())throw new AssertionError("Selected local file could not be sent");
                browser.local.copyButton.performClick();
            });
            await(()->!browser.busy,"UI send did not finish");
            if(browser.queue.isPaused())throw new IOException("UI send paused: "+browser.status.getText());
            File sent=new File(folder,"ui-sent-check.bin");client.download("/sdcard/desktop-fixture/photo.jpg",sent,new File(activity.getFilesDir(),"ui-check"),null);
            if(!java.util.Arrays.equals(java.nio.file.Files.readAllBytes(sent.toPath()),new byte[]{1,2,3,4,5}))throw new IOException("UI send content did not match");
            await(()->browser.remote.items.size()==2,"Remote folder did not refresh after sending");
            verifyOnMain(()->{
                browser.receiveTab.performClick();
                if(browser.local.panel.getVisibility()!=android.view.View.GONE||browser.remote.panel.getVisibility()!=android.view.View.VISIBLE)throw new AssertionError("Receive tab did not switch panes");
                select(browser.remote,"photo.txt");
                if(browser.remote.deleteButton.isEnabled())throw new AssertionError("Read/write peer exposed deletion");
                browser.remote.copyButton.performClick();
            });
            await(()->!browser.busy,"UI receive did not finish");
            if(browser.queue.isPaused()||!new File(folder,"photo.txt").isFile())throw new IOException("UI receive failed");
            if(!new String(java.nio.file.Files.readAllBytes(new File(folder,"photo.txt").toPath()),"UTF-8").equals("desktop to Android"))throw new IOException("UI receive content did not match");
            verifyOnMain(()->{browser.remote.toggleGrid();if(!browser.remote.selected().isEmpty()||browser.remote.copyButton.isEnabled())throw new AssertionError("Grid switch retained an unintended selection");browser.remote.toggleGrid();});
            waitForIdleSync();capture("browserPreview");
            runOnMainSync(()->browser.finish());
        }
        result.putString("result","Android received and sent verified files with the desktop; Android peer browser opened");
    }else{
        File stop=new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),"Skiff-emulator-stop");
        for(int i=0;i<600&&!stop.exists();i++)Thread.sleep(1000);
        result.putString("result","Android keystore TLS server smoke check completed");
    }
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
 interface UICondition{boolean satisfied();}
 void verifyOnMain(Runnable action){
  java.util.concurrent.atomic.AtomicReference<Throwable> failure=new java.util.concurrent.atomic.AtomicReference<>();
  runOnMainSync(()->{try{action.run();}catch(Throwable error){failure.set(error);}});
  if(failure.get()!=null)throw new IllegalStateException("UI check failed: "+failure.get().getMessage(),failure.get());
 }
 void await(UICondition condition,String failure)throws Exception{
  for(int attempt=0;attempt<200;attempt++){
   java.util.concurrent.atomic.AtomicBoolean ready=new java.util.concurrent.atomic.AtomicBoolean();
   runOnMainSync(()->ready.set(condition.satisfied()));if(ready.get())return;Thread.sleep(50);
  }
  throw new IOException(failure);
 }
 void select(RemoteFilesActivity.Pane pane,String name){
  for(int index=0;index<pane.items.size();index++)if(pane.items.get(index).name.equals(name)){pane.list.setItemChecked(index,true);pane.measure();return;}
  throw new AssertionError("UI fixture not listed: "+name);
 }
 void capture(String argument)throws Exception{
  String path=arguments==null?null:arguments.getString(argument);if(path==null)return;
  Thread.sleep(300);android.graphics.Bitmap screenshot=getUiAutomation().takeScreenshot();
  if(screenshot==null)throw new IOException("Could not capture the app UI");
  try(FileOutputStream output=new FileOutputStream(path)){screenshot.compress(android.graphics.Bitmap.CompressFormat.PNG,100,output);}finally{screenshot.recycle();}
 }
 static boolean deleteTree(File file){
  boolean removed=true;
  File[] children=file.listFiles();
  if(children!=null)for(File child:children)removed&=deleteTree(child);
  return file.delete()&&removed;
 }
}
