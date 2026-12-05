package local.personal.skiff;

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
    LinearLayout fileAccessCard,sessionCard;
    Button receiveButton,stopButton,nextAddressButton,revealLinkButton,shareLinkButton;
    TextView accessSummary,sessionBadge,sessionTitle,sessionHint;
    boolean sharing,linkRevealed;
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
        ScrollView scroll=new ScrollView(this);scroll.setFillViewport(true);scroll.setClipToPadding(false);
        body=SkiffTheme.column(this);body.setPadding(0,SkiffTheme.dp(this,12),0,SkiffTheme.dp(this,12));scroll.addView(body);setContentView(scroll);SkiffTheme.install(this,scroll,24);
        LinearLayout brand=new LinearLayout(this);brand.setGravity(Gravity.CENTER_VERTICAL);
        ImageView logo=new ImageView(this);logo.setImageDrawable(getApplicationInfo().loadIcon(getPackageManager()));logo.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        brand.addView(logo,new LinearLayout.LayoutParams(SkiffTheme.dp(this,46),SkiffTheme.dp(this,46)));
        LinearLayout wordmark=SkiffTheme.column(this);wordmark.setPadding(SkiffTheme.dp(this,12),0,0,0);wordmark.addView(label("Skiff",24,SkiffTheme.TEXT,true));
        TextView eyebrow=label("LOCAL FILE TRANSFER",10,SkiffTheme.MUTED,true);eyebrow.setLetterSpacing(.14f);SkiffTheme.add(wordmark,eyebrow,4);brand.addView(wordmark,new LinearLayout.LayoutParams(0,-2,1));
        sessionBadge=label("PRIVATE",10,SkiffTheme.CYAN,true);sessionBadge.setPadding(SkiffTheme.dp(this,10),SkiffTheme.dp(this,7),SkiffTheme.dp(this,10),SkiffTheme.dp(this,7));sessionBadge.setBackground(SkiffTheme.surface(this,0xFF173047,20));brand.addView(sessionBadge);body.addView(brand);
        SkiffTheme.add(body,label("Move files.\nStay in control.",34,SkiffTheme.TEXT,true),30);
        SkiffTheme.add(body,label("Phone, Mac or Windows. No cloud in between.",15,SkiffTheme.MUTED,false),12);
        LinearLayout send=SkiffTheme.card(this);android.graphics.drawable.GradientDrawable sendBackground=new android.graphics.drawable.GradientDrawable(android.graphics.drawable.GradientDrawable.Orientation.TL_BR,new int[]{0xFF163766,0xFF142440});sendBackground.setCornerRadius(SkiffTheme.dp(this,22));sendBackground.setStroke(SkiffTheme.dp(this,1),0xFF28528D);send.setBackground(sendBackground);
        SkiffTheme.add(send,label("01  /  SEND",11,SkiffTheme.CYAN,true),0);SkiffTheme.add(send,label("Pick the other device.",22,SkiffTheme.TEXT,true),12);
        SkiffTheme.add(send,label("Scan its Skiff QR, then choose what to copy. You can receive files there too.",14,SkiffTheme.MUTED,false),8);
        SkiffTheme.add(send,SkiffTheme.button(this,"Scan QR to connect",true,()->{if(requireFileAccess())startActivityForResult(new Intent(this,ScanLaptopActivity.class),42);}),18);SkiffTheme.add(body,send,26);
        LinearLayout receive=SkiffTheme.card(this);SkiffTheme.add(receive,label("02  /  RECEIVE",11,SkiffTheme.CYAN,true),0);
        SkiffTheme.add(receive,label("Bring files to this phone.",21,SkiffTheme.TEXT,true),12);SkiffTheme.add(receive,label("Show a private QR for another device to connect. You decide its access.",14,SkiffTheme.MUTED,false),8);
        receiveButton=SkiffTheme.button(this,"Receive files",false,()->startSharing());SkiffTheme.add(receive,receiveButton,16);SkiffTheme.add(body,receive,14);
        fileAccessCard=SkiffTheme.card(this);SkiffTheme.add(fileAccessCard,label("One quick setup",17,SkiffTheme.TEXT,true),0);
        SkiffTheme.add(fileAccessCard,label("Allow Skiff to browse shared storage. Protected app folders stay private.",14,SkiffTheme.MUTED,false),8);
        SkiffTheme.add(fileAccessCard,SkiffTheme.button(this,"Allow file access",false,()->fileAccessSettings()),14);SkiffTheme.add(body,fileAccessCard,14);
        status=label("Ready when you are.",13,SkiffTheme.MUTED,false);status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);SkiffTheme.add(body,status,18);
        sessionCard=SkiffTheme.card(this);sessionTitle=label("Your private connection",21,SkiffTheme.TEXT,true);SkiffTheme.add(sessionCard,sessionTitle,0);
        sessionHint=label("Scan from the other device. Keep this QR and its link private.",14,SkiffTheme.MUTED,false);SkiffTheme.add(sessionCard,sessionHint,8);
        qr=new ImageView(this);qr.setContentDescription("Private Skiff pairing QR");qr.setScaleType(ImageView.ScaleType.FIT_CENTER);qr.setBackground(SkiffTheme.surface(this,Color.WHITE,14));qr.setPadding(16,16,16,16);
        LinearLayout.LayoutParams qrLayout=new LinearLayout.LayoutParams(-1,SkiffTheme.dp(this,244));qrLayout.topMargin=SkiffTheme.dp(this,18);sessionCard.addView(qr,qrLayout);
        shareLinkButton=SkiffTheme.button(this,"Share private link",true,()->shareLink());SkiffTheme.add(sessionCard,shareLinkButton,16);
        revealLinkButton=SkiffTheme.button(this,"Show private link",false,()->{linkRevealed=!linkRevealed;updateLinkVisibility();});SkiffTheme.add(sessionCard,revealLinkButton,8);
        links=label("",12,SkiffTheme.MUTED,false);links.setTextIsSelectable(true);links.setTypeface(Typeface.MONOSPACE);SkiffTheme.add(sessionCard,links,12);
        nextAddressButton=SkiffTheme.button(this,"Try another network address",false,()->{if(!pairingLinks.isEmpty()){Collections.rotate(pairingLinks,-1);showPairing();}});SkiffTheme.add(sessionCard,nextAddressButton,8);
        stopButton=SkiffTheme.button(this,"Stop sharing",false,()->stopSharing());stopButton.setTextColor(SkiffTheme.DANGER);SkiffTheme.add(sessionCard,stopButton,8);SkiffTheme.add(body,sessionCard,14);sessionCard.setVisibility(View.GONE);
        LinearLayout permissions=SkiffTheme.column(this);allowWrite=new CheckBox(this);allowWrite.setText("Allow uploads & new folders");allowWrite.setTextColor(SkiffTheme.TEXT);allowWrite.setTextSize(14);allowWrite.setMinHeight(SkiffTheme.dp(this,48));allowWrite.setChecked(b==null||b.getBoolean("write",true));permissions.addView(allowWrite);
        allowDelete=new CheckBox(this);allowDelete.setText("Allow permanent deletion");allowDelete.setTextColor(SkiffTheme.DANGER);allowDelete.setTextSize(14);allowDelete.setMinHeight(SkiffTheme.dp(this,48));allowDelete.setChecked(b!=null&&b.getBoolean("delete",false));permissions.addView(allowDelete);
        SkiffTheme.add(permissions,label("Deletion is off by default. While sharing, stop the session before changing permissions.",13,SkiffTheme.MUTED,false),8);
        accessSummary=label("",12,SkiffTheme.MUTED,false);SkiffTheme.add(permissions,accessSummary,10);disclosure("Sharing permissions",permissions);
        allowWrite.setOnCheckedChangeListener((button,checked)->updateAccessSummary());allowDelete.setOnCheckedChangeListener((button,checked)->updateAccessSummary());updateAccessSummary();
        LinearLayout options=SkiffTheme.column(this);SkiffTheme.add(options,label("Use the same Wi-Fi, or connect the other device to this phone’s hotspot. Copying needs no internet.",14,SkiffTheme.MUTED,false),0);
        SkiffTheme.add(options,SkiffTheme.button(this,"Connect with a private link",false,()->promptLink()),14);
        SkiffTheme.add(options,SkiffTheme.button(this,"Wi-Fi settings",false,()->startActivity(new Intent(Settings.ACTION_WIFI_SETTINGS))),8);
        SkiffTheme.add(options,SkiffTheme.button(this,"Hotspot settings",false,()->{try{startActivity(new Intent("android.settings.TETHER_SETTINGS"));}catch(Exception error){startActivity(new Intent(Settings.ACTION_WIRELESS_SETTINGS));}}),8);
        SkiffTheme.add(options,SkiffTheme.button(this,"Review file access",false,()->fileAccessSettings()),8);
        SkiffTheme.add(options,label("For the Mac’s Wireless QR, scan here and then click Connect phone on your Mac. Sharing continues in the visible notification.",13,SkiffTheme.MUTED,false),14);disclosure("Connection options",options);
        TextView footer=label("Your originals stay. Copies are verified.",12,SkiffTheme.MUTED,false);footer.setGravity(Gravity.CENTER);SkiffTheme.add(body,footer,24);
    }
    TextView label(String value,int size,int color,boolean bold){return SkiffTheme.text(this,value,size,color,bold);}
    void disclosure(String title,LinearLayout content){
        LinearLayout card=SkiffTheme.card(this);Button toggle=SkiffTheme.button(this,title+"  +",false,()->{});content.setVisibility(View.GONE);
        toggle.setOnClickListener(view->{boolean open=content.getVisibility()!=View.VISIBLE;content.setVisibility(open?View.VISIBLE:View.GONE);toggle.setText(title+(open?"  −":"  +"));});card.addView(toggle);SkiffTheme.add(card,content,12);SkiffTheme.add(body,card,12);
    }
    boolean requireFileAccess(){if(Environment.isExternalStorageManager())return true;status.setText("Allow file access in One quick setup, then try again.");fileAccessCard.setVisibility(View.VISIBLE);fileAccessCard.requestRectangleOnScreen(new Rect(0,0,fileAccessCard.getWidth(),fileAccessCard.getHeight()),false);return false;}
    void fileAccessSettings(){startActivity(new Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,Uri.parse("package:"+getPackageName())));}
    void promptLink(){if(!requireFileAccess())return;EditText link=new EditText(this);link.setHint("skiff://pair?…");link.setInputType(android.text.InputType.TYPE_CLASS_TEXT|android.text.InputType.TYPE_TEXT_VARIATION_URI);link.setSingleLine(false);
        new AlertDialog.Builder(this).setTitle("Connect a device").setMessage("Paste its private Skiff pairing link.").setView(link).setNegativeButton("Cancel",null).setPositiveButton("Connect",(dialog,which)->openPeer(link.getText().toString().trim())).show();}
    void shareLink(){if(activeLink.isEmpty())return;Intent share=new Intent(Intent.ACTION_SEND);share.setType("text/plain");share.putExtra(Intent.EXTRA_TEXT,activeLink);startActivity(Intent.createChooser(share,"Pair a device"));}
    void updateLinkVisibility(){links.setVisibility(linkRevealed?View.VISIBLE:View.GONE);revealLinkButton.setText(linkRevealed?"Hide private link":"Show private link");}
    void updateAccessSummary(){accessSummary.setText((allowWrite.isChecked()?"Uploads allowed":"Read-only")+" · "+(allowDelete.isChecked()?"Deletion allowed":"Deletion blocked"));receiveButton.setText(sharing?"Sharing is active":allowWrite.isChecked()?"Receive files":"Start read-only sharing");}
    @Override protected void onResume(){super.onResume();if(fileAccessCard!=null)fileAccessCard.setVisibility(Environment.isExternalStorageManager()?View.GONE:View.VISIBLE);}
    @Override protected void onSaveInstanceState(Bundle state){super.onSaveInstanceState(state);state.putBoolean("write",allowWrite.isChecked());state.putBoolean("delete",allowDelete.isChecked());}
    @Override protected void onStart(){
        super.onStart();
        IntentFilter filter=new IntentFilter(BridgeService.ACTION_STATE);
        if(Build.VERSION.SDK_INT>=33)registerReceiver(sharingUpdates,filter,Context.RECEIVER_NOT_EXPORTED);else registerReceiver(sharingUpdates,filter);
        receiverRegistered=true;applySharingState(BridgeService.snapshot());
    }
    @Override protected void onStop(){if(receiverRegistered){unregisterReceiver(sharingUpdates);receiverRegistered=false;}super.onStop();}
    void stopSharing() { BridgeService.stop(this); }
    void startSharing() {
        if (!requireFileAccess()) return;
        status.setText("Starting…");
        BridgeService.start(this,allowWrite.isChecked(),allowDelete.isChecked());
    }
    @Override protected void onActivityResult(int request,int result,Intent data) {
        super.onActivityResult(request,result,data);
        if(request==42&&result==RESULT_OK&&data!=null){String link=data.getStringExtra("laptop");if(link!=null&&link.startsWith("skiff://pair?"))openPeer(link);else pairLaptop(link);}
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
            qr.setVisibility(View.VISIBLE);qr.setImageBitmap(bitmap);links.setText(activeLink);nextAddressButton.setVisibility(pairingLinks.size()>1?View.VISIBLE:View.GONE);updateLinkVisibility();
        } catch(Exception e) { status.setText(e.toString()); }
    }
    void applySharingState(BridgeService.State next){
        if(status==null)return;
        status.setText(next.message==null||next.message.equals("Wireless is off")?"Ready to connect · sharing is off":next.message);
        boolean wasSharing=sharing;sharing=next.sharing;
        if(next.sharing){allowWrite.setChecked(next.write);allowDelete.setChecked(next.delete);}else if(wasSharing){allowWrite.setChecked(true);allowDelete.setChecked(false);}
        allowWrite.setEnabled(!next.sharing);allowDelete.setEnabled(!next.sharing);
        receiveButton.setEnabled(!next.sharing);receiveButton.setAlpha(next.sharing?.55f:1f);sessionBadge.setText(next.sharing?"SHARING":"PRIVATE");updateAccessSummary();
        pairingLinks=new ArrayList<>(next.links);
        shareLinkButton.setVisibility(pairingLinks.isEmpty()?View.GONE:View.VISIBLE);
        sessionTitle.setText(pairingLinks.isEmpty()?"Connection active":"Your private connection");
        sessionHint.setText(pairingLinks.isEmpty()?"Sharing continues in the Skiff notification. Stop sharing to end this session.":"Scan from the other device. Keep this QR and its link private.");
        sessionCard.setVisibility(next.sharing?View.VISIBLE:View.GONE);
        stopButton.setVisibility(next.sharing?View.VISIBLE:View.GONE);
        if(pairingLinks.isEmpty()){
            activeLink="";linkRevealed=false;qr.setImageDrawable(null);qr.setVisibility(View.GONE);links.setText("");links.setVisibility(View.GONE);revealLinkButton.setVisibility(View.GONE);nextAddressButton.setVisibility(View.GONE);
        }else{revealLinkButton.setVisibility(View.VISIBLE);showPairing();}
    }

    static String hex(byte[] data) { StringBuilder b=new StringBuilder();for(byte n:data)b.append(String.format(Locale.US,"%02x",n&255));return b.toString(); }
        static BridgeServer createServer(MainActivity app)throws Exception {
            return BridgeService.createServer(app,SharePermissions.fullAccess());
        }

}
