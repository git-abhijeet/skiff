package local.personal.phonebridge;

import android.app.*;
import android.content.*;
import android.os.*;
import android.security.keystore.*;
import java.io.*;
import java.net.*;
import java.security.*;
import java.util.*;
import javax.net.ssl.*;
import javax.security.auth.x500.X500Principal;

public final class BridgeService extends Service {
    static final String ACTION_STATE="local.personal.phonebridge.SHARING_STATE";
    private static final String ACTION_START="local.personal.phonebridge.START_SHARING";
    private static final String ACTION_PAIR="local.personal.phonebridge.PAIR_LAPTOP";
    private static final String ACTION_STOP="local.personal.phonebridge.STOP_SHARING";
    private static final String CHANNEL="phonebridge-sharing";
    private static final int NOTIFICATION_ID=41;
    private static final Object STATE_LOCK=new Object();
    private static State state=new State("Wireless is off",new ArrayList<>(),false,true,false);

    static final class State {
        final String message;
        final ArrayList<String> links;
        final boolean sharing;
        final boolean write;
        final boolean delete;
        State(String message,List<String> links,boolean sharing,boolean write,boolean delete){
            this.message=message;this.links=new ArrayList<>(links);this.sharing=sharing;this.write=write;this.delete=delete;
        }
    }

    private final Object serverLock=new Object();
    private BridgeServer server;
    private int generation;
    private volatile boolean sessionWrite=true;
    private volatile boolean sessionDelete;

    static State snapshot(){
        synchronized(STATE_LOCK){return new State(state.message,state.links,state.sharing,state.write,state.delete);}
    }

    static void start(Context context,boolean write,boolean delete){
        Intent intent=new Intent(context,BridgeService.class).setAction(ACTION_START)
            .putExtra("write",write).putExtra("delete",delete);
        startForeground(context,intent);
    }

    static void pair(Context context,String invitation,boolean write,boolean delete){
        Intent intent=new Intent(context,BridgeService.class).setAction(ACTION_PAIR)
            .putExtra("invitation",invitation).putExtra("write",write).putExtra("delete",delete);
        startForeground(context,intent);
    }

    static void stop(Context context){
        context.startService(new Intent(context,BridgeService.class).setAction(ACTION_STOP));
    }

    private static void startForeground(Context context,Intent intent){
        if(Build.VERSION.SDK_INT>=26)context.startForegroundService(intent);else context.startService(intent);
    }

    @Override public void onCreate(){
        super.onCreate();
        if(Build.VERSION.SDK_INT>=26){
            NotificationChannel channel=new NotificationChannel(CHANNEL,"PhoneBridge sharing",NotificationManager.IMPORTANCE_LOW);
            channel.setDescription("Shown while another paired device can access shared files.");
            getSystemService(NotificationManager.class).createNotificationChannel(channel);
        }
    }

    @Override public int onStartCommand(Intent intent,int flags,int startId){
        String action=intent==null?null:intent.getAction();
        if(ACTION_STOP.equals(action)){stopSharing("Wireless is off. Previous pairing links no longer work.");return START_NOT_STICKY;}
        if(!ACTION_START.equals(action)&&!ACTION_PAIR.equals(action)){stopSelf(startId);return START_NOT_STICKY;}
        startForeground(NOTIFICATION_ID,notification("Starting secure sharing…"));
        boolean write=intent.getBooleanExtra("write",true);
        boolean delete=intent.getBooleanExtra("delete",false);
        String invitation=ACTION_PAIR.equals(action)?intent.getStringExtra("invitation"):null;
        begin(invitation,write,delete,startId);
        return START_NOT_STICKY;
    }

    private void begin(String invitation,boolean write,boolean delete,int startId){
        final int attempt;
        synchronized(serverLock){
            sessionWrite=write;sessionDelete=delete;
            generation++;attempt=generation;
            if(server!=null)server.close();
            server=null;
        }
        publish("Starting secure sharing…",Collections.emptyList(),true);
        new Thread(()->{
            BridgeServer started=null;
            try{
                started=createServer(this,new SharePermissions(true,write,delete));
                ArrayList<String> links=new ArrayList<>();
                if(invitation!=null){
                    LaptopInvitation laptop=new LaptopInvitation(invitation);
                    laptop.connect(started,Build.MODEL);
                    synchronized(serverLock){
                        if(generation!=attempt){started.close();return;}
                        server=started;
                        ready("Ready for "+laptop.name+". Click Connect phone on the Mac. Access: "+accessDescription(write,delete)+".",links);
                    }
                    return;
                }
                for(NetworkInterface iface:Collections.list(NetworkInterface.getNetworkInterfaces())){
                    if(!iface.isUp())continue;
                    for(InetAddress address:Collections.list(iface.getInetAddresses())){
                        if(address instanceof Inet4Address&&address.isSiteLocalAddress()&&!address.isLoopbackAddress()){
                            links.add("phonebridge://pair?host="+address.getHostAddress()+"&port="+started.port+"&token="+started.token+"&pin="+started.pin);
                        }
                    }
                }
                if(links.isEmpty())links.add("phonebridge://pair?host=127.0.0.1&port="+started.port+"&token="+started.token+"&pin="+started.pin);
                synchronized(serverLock){
                    if(generation!=attempt){started.close();return;}
                    server=started;
                    ready("Ready to pair. Shared access is "+accessDescription(write,delete)+".",links);
                }
            }catch(Exception error){
                if(started!=null)started.close();
                String message="Could not start: "+error.getMessage();
                new Handler(Looper.getMainLooper()).post(()->failStart(attempt,startId,message));
            }
        },"PhoneBridge-sharing-start").start();
    }

    private void failStart(int attempt,int startId,String message){
        synchronized(serverLock){
            if(generation!=attempt)return;
            server=null;sessionWrite=true;sessionDelete=false;
            publish(message,Collections.emptyList(),false);
        }
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf(startId);
    }

    private static String accessDescription(boolean write,boolean delete){
        return "read"+(write?", write":"")+(delete?", delete":"");
    }

    private void ready(String message,List<String> links){
        publish(message,links,true);
        getSystemService(NotificationManager.class).notify(NOTIFICATION_ID,notification(message));
    }

    private void stopSharing(String message){
        synchronized(serverLock){
            generation++;
            if(server!=null)server.close();
            server=null;
            sessionWrite=true;sessionDelete=false;
            publish(message,Collections.emptyList(),false);
        }
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
    }

    private void publish(String message,List<String> links,boolean sharing){
        synchronized(STATE_LOCK){state=new State(message,links,sharing,sessionWrite,sessionDelete);}
        Intent update=new Intent(ACTION_STATE).setPackage(getPackageName());
        update.putExtra("message",message);update.putStringArrayListExtra("links",new ArrayList<>(links));update.putExtra("sharing",sharing);update.putExtra("write",sessionWrite);update.putExtra("delete",sessionDelete);
        sendBroadcast(update);
    }

    private Notification notification(String text){
        Intent open=new Intent(this,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP);
        PendingIntent content=PendingIntent.getActivity(this,0,open,PendingIntent.FLAG_UPDATE_CURRENT|PendingIntent.FLAG_IMMUTABLE);
        Intent stop=new Intent(this,BridgeService.class).setAction(ACTION_STOP);
        PendingIntent stopAction=PendingIntent.getService(this,1,stop,PendingIntent.FLAG_UPDATE_CURRENT|PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Builder(this,CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("PhoneBridge sharing is active")
            .setContentText(text)
            .setContentIntent(content)
            .setOngoing(true)
            .addAction(new Notification.Action.Builder(null,"Stop sharing",stopAction).build())
            .build();
    }

    @Override public void onDestroy(){
        synchronized(serverLock){
            generation++;
            if(server!=null)server.close();
            server=null;
        }
        sessionWrite=true;sessionDelete=false;
        publish("Wireless sharing stopped.",Collections.emptyList(),false);
        super.onDestroy();
    }

    @Override public void onTimeout(int startId,int foregroundServiceType){
        stopSharing("Android ended the sharing session after its foreground-service time limit.");
    }

    @Override public android.os.IBinder onBind(Intent intent){return null;}

    static BridgeServer createServer(Context context,SharePermissions permissions)throws Exception {
        List<File> roots=new ArrayList<>();
        roots.add(Environment.getExternalStorageDirectory().getCanonicalFile());
        for(File f:context.getExternalFilesDirs(null))if(f!=null){
            File root=f;for(int i=0;i<4;i++)root=root.getParentFile();
            root=root.getCanonicalFile();if(!roots.contains(root)&&root.canRead())roots.add(root);
        }
        KeyStore keys=KeyStore.getInstance("AndroidKeyStore");keys.load(null);
        String alias="phonebridge-tls-ec-v1";
        if(!keys.containsAlias(alias)){
            KeyPairGenerator generator=KeyPairGenerator.getInstance("EC","AndroidKeyStore");
            generator.initialize(new KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_SIGN)
                .setAlgorithmParameterSpec(new java.security.spec.ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_NONE,KeyProperties.DIGEST_SHA256)
                .setCertificateSubject(new X500Principal("CN=PhoneBridge"))
                .setCertificateNotBefore(new Date(0)).setCertificateNotAfter(new Date(4102444800000L)).build());
            generator.generateKeyPair();
        }
        String pin=BridgeServer.hex(MessageDigest.getInstance("SHA-256").digest(keys.getCertificate(alias).getEncoded()));
        final PrivateKey privateKey=(PrivateKey)keys.getKey(alias,null);
        final java.security.cert.X509Certificate certificate=(java.security.cert.X509Certificate)keys.getCertificate(alias);
        X509ExtendedKeyManager manager=new X509ExtendedKeyManager(){
            public String[] getClientAliases(String type,Principal[] issuers){return null;}
            public String chooseClientAlias(String[] types,Principal[] issuers,Socket socket){return null;}
            public String[] getServerAliases(String type,Principal[] issuers){return type.startsWith("EC")?new String[]{alias}:null;}
            public String chooseServerAlias(String type,Principal[] issuers,Socket socket){return type.startsWith("EC")?alias:null;}
            public String chooseEngineServerAlias(String type,Principal[] issuers,SSLEngine engine){return type.startsWith("EC")?alias:null;}
            public java.security.cert.X509Certificate[] getCertificateChain(String chosen){return alias.equals(chosen)?new java.security.cert.X509Certificate[]{certificate}:null;}
            public PrivateKey getPrivateKey(String chosen){return alias.equals(chosen)?privateKey:null;}
        };
        SSLContext tls=SSLContext.getInstance("TLS");tls.init(new KeyManager[]{manager},null,new SecureRandom());
        return new BridgeServer(roots,Build.MODEL,tls,pin,permissions);
    }
}
