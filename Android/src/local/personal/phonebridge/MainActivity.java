package local.personal.phonebridge;

import android.app.*;
import android.Manifest;
import android.os.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.provider.Settings;
import android.graphics.*;
import android.view.*;
import android.widget.*;
import android.security.keystore.*;
import java.io.*;
import java.net.*;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import javax.net.ssl.*;
import javax.security.auth.x500.X500Principal;
import org.json.*;
import com.google.zxing.*;
import com.google.zxing.common.BitMatrix;

public class MainActivity extends Activity {
    TextView status, links;
    LinearLayout body;
    ImageView qr;
    CheckBox allowWrite,allowDelete;
    Handler main = new Handler(Looper.getMainLooper());
    List<String> pairingLinks = new ArrayList<>();
    String activeLink = "";
    boolean receiverRegistered;
    final BroadcastReceiver sharingUpdates=new BroadcastReceiver(){
        @Override public void onReceive(Context context,Intent intent){applySharingState(new BridgeService.State(
            intent.getStringExtra("message"),
            intent.getStringArrayListExtra("links")==null?Collections.emptyList():intent.getStringArrayListExtra("links"),
            intent.getBooleanExtra("sharing",false),
            intent.getBooleanExtra("write",true),
            intent.getBooleanExtra("delete",false)));
        }
    };
    @Override public void onCreate(Bundle b) {
        super.onCreate(b);
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},2);
        ScrollView scroll = new ScrollView(this);
        body = new LinearLayout(this); body.setOrientation(LinearLayout.VERTICAL); body.setPadding(28,60,28,32); scroll.addView(body); setContentView(scroll);
        text("PhoneBridge",26);
        text("Your Android, Mac and Windows files, together",17);
        text("With a router: join the same Wi-Fi on both devices.\nWithout a router: turn on this phone’s hotspot and connect the Mac to it. No internet is needed for copying.",16);
        button("Open Wi-Fi settings", v -> startActivity(new Intent(Settings.ACTION_WIFI_SETTINGS)));
        button("Open hotspot settings", v -> { try { startActivity(new Intent("android.settings.TETHER_SETTINGS")); } catch (Exception e) { startActivity(new Intent(Settings.ACTION_WIRELESS_SETTINGS)); } });
        text("Allow access to shared files to browse internal storage and a memory card. Protected app folders are unavailable. You choose whether paired devices may upload or permanently delete shared files.",15);
        button("Allow file access", v -> startActivity(new Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,Uri.parse("package:"+getPackageName()))));
        allowWrite=new CheckBox(this);allowWrite.setText("Allow uploads and new folders");allowWrite.setChecked(true);body.addView(allowWrite);
        allowDelete=new CheckBox(this);allowDelete.setText("Allow permanent deletion (off by default)");allowDelete.setChecked(false);body.addView(allowDelete);
        button("Scan laptop QR", v -> {
            if(!Environment.isExternalStorageManager()){status.setText("Tap Allow file access first, then enable access for PhoneBridge.");return;}
            startActivityForResult(new Intent(this,ScanLaptopActivity.class),42);
        });
        button("Share this phone", v -> startSharing());
        button("Connect another device using link", v -> {
            if(!Environment.isExternalStorageManager()){status.setText("Allow file access first.");return;}
            EditText link=new EditText(this);
            new AlertDialog.Builder(this).setTitle("Connect device").setMessage("Paste its PhoneBridge pairing link. Use Scan laptop QR to scan a shared-folder QR instead.").setView(link).setNegativeButton("Cancel",null).setPositiveButton("Connect",(d,w)->openPeer(link.getText().toString())).show();
        });
        button("Stop wireless", v -> stopSharing());
        status=text("Wireless is off",17);
        qr=new ImageView(this); qr.setVisibility(View.GONE); body.addView(qr,new LinearLayout.LayoutParams(-1,650));
        links=text("",13); links.setTextIsSelectable(true);
        button("Next network address", v -> { if (!pairingLinks.isEmpty()) { Collections.rotate(pairingLinks,-1); showPairing(); } });
        button("Share pairing link", v -> { if (!activeLink.isEmpty()) { Intent share = new Intent(Intent.ACTION_SEND);share.setType("text/plain");share.putExtra(Intent.EXTRA_TEXT,activeLink);startActivity(Intent.createChooser(share,"Pair your Mac")); } });
        text("On Mac: open PhoneBridge → Wireless to display the laptop QR. Tap Scan laptop QR here, then click Connect phone on your Mac. Sharing continues through the visible PhoneBridge notification. Stop sharing when finished.",15);
    }
    TextView text(String value,int size) { TextView t=new TextView(this);t.setText(value);t.setTextSize(size);t.setPadding(0,12,0,12);body.addView(t);return t; }
    void button(String title,View.OnClickListener click) { Button b=new Button(this);b.setText(title);b.setOnClickListener(click);body.addView(b); }
    @Override protected void onStart(){
        super.onStart();
        IntentFilter filter=new IntentFilter(BridgeService.ACTION_STATE);
        if(Build.VERSION.SDK_INT>=33)registerReceiver(sharingUpdates,filter,Context.RECEIVER_NOT_EXPORTED);else registerReceiver(sharingUpdates,filter);
        receiverRegistered=true;applySharingState(BridgeService.snapshot());
    }
    @Override protected void onStop(){if(receiverRegistered){unregisterReceiver(sharingUpdates);receiverRegistered=false;}super.onStop();}
    void stopSharing() { BridgeService.stop(this); }
    void startSharing() {
        if (!Environment.isExternalStorageManager()) { status.setText("Tap Allow file access first, then enable access for PhoneBridge.");return; }
        status.setText("Starting…");
        BridgeService.start(this,allowWrite.isChecked(),allowDelete.isChecked());
    }
    @Override protected void onActivityResult(int request,int result,Intent data) {
        super.onActivityResult(request,result,data);
        if(request==42&&result==RESULT_OK&&data!=null){String link=data.getStringExtra("laptop");if(link!=null&&link.startsWith("phonebridge://pair?"))openPeer(link);else pairLaptop(link);}
    }
    void openPeer(String link){try{new PeerLink(link);startActivity(new Intent(this,RemoteFilesActivity.class).putExtra("peer",link));}catch(Exception e){status.setText(e.getMessage());}}
    void pairLaptop(String link) {
        if(!Environment.isExternalStorageManager()){status.setText("Allow file access first.");return;}
        if(link==null||link.trim().isEmpty()){status.setText("The laptop QR did not contain a usable invitation. Scan a new QR.");return;}
        status.setText("Connecting to your laptop…");
        BridgeService.pair(this,link,allowWrite.isChecked(),allowDelete.isChecked());
    }
    void showPairing() {
        try {
            activeLink=pairingLinks.get(0);
            BitMatrix matrix=new com.google.zxing.qrcode.QRCodeWriter().encode(activeLink,BarcodeFormat.QR_CODE,600,600);
            Bitmap bitmap=Bitmap.createBitmap(600,600,Bitmap.Config.ARGB_8888);
            for(int y=0;y<600;y++)for(int x=0;x<600;x++)bitmap.setPixel(x,y,matrix.get(x,y)?Color.BLACK:Color.WHITE);
            qr.setVisibility(View.VISIBLE);qr.setImageBitmap(bitmap);links.setText(activeLink);
        } catch(Exception e) { status.setText(e.toString()); }
    }
    void applySharingState(BridgeService.State next){
        if(status==null)return;
        status.setText(next.message==null?"Wireless is off":next.message);
        allowWrite.setChecked(next.sharing?next.write:true);allowDelete.setChecked(next.sharing&&next.delete);
        allowWrite.setEnabled(!next.sharing);allowDelete.setEnabled(!next.sharing);
        pairingLinks=new ArrayList<>(next.links);
        if(pairingLinks.isEmpty()){
            activeLink="";qr.setImageDrawable(null);qr.setVisibility(View.GONE);links.setText("");
        }else showPairing();
    }

    static String hex(byte[] data) { StringBuilder b=new StringBuilder();for(byte n:data)b.append(String.format(Locale.US,"%02x",n&255));return b.toString(); }
        static BridgeServer createServer(MainActivity app)throws Exception {
            return BridgeService.createServer(app,SharePermissions.fullAccess());
        }

}
