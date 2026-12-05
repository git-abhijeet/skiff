package local.personal.skiff;
import android.app.*;
import android.os.*;
import android.Manifest;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.*;
import android.hardware.camera2.*;
import android.media.Image;
import android.media.ImageReader;
import android.util.Size;
import android.view.*;
import android.widget.*;
import java.nio.ByteBuffer;
import java.util.*;
import com.google.zxing.*;
import com.google.zxing.common.HybridBinarizer;

public class ScanLaptopActivity extends Activity implements TextureView.SurfaceTextureListener {
 TextureView preview;TextView status;
 HandlerThread worker;Handler background;Handler main=new Handler(Looper.getMainLooper());
 CameraDevice camera;CameraCaptureSession session;ImageReader reader;Surface surface;
 volatile boolean active=false,found=false,opening=false;
 long lastFrame=0;
 @Override public void onCreate(Bundle saved) {
  super.onCreate(saved);
  LinearLayout body=SkiffTheme.column(this);
  TextView title=SkiffTheme.text(this,"Scan a Skiff QR",26,SkiffTheme.TEXT,true);body.addView(title);
  status=SkiffTheme.text(this,"Point your camera at the QR shown by Skiff on the other device.",15,SkiffTheme.MUTED,false);status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);SkiffTheme.add(body,status,10);
  preview=new TextureView(this);preview.setContentDescription("Camera preview for scanning a Skiff pairing QR");preview.setSurfaceTextureListener(this);LinearLayout.LayoutParams cameraLayout=new LinearLayout.LayoutParams(-1,0,1);cameraLayout.topMargin=SkiffTheme.dp(this,20);cameraLayout.bottomMargin=SkiffTheme.dp(this,16);body.addView(preview,cameraLayout);
  body.addView(SkiffTheme.button(this,"Cancel scanning",false,()->finish()));setContentView(body);SkiffTheme.install(this,body,20);
  worker=new HandlerThread("Skiff-QR-camera");worker.start();background=new Handler(worker.getLooper());
  if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED)requestPermissions(new String[]{Manifest.permission.CAMERA},1);
 }
 @Override public void onResume(){super.onResume();active=true;if(preview.isAvailable())openCamera();}
 @Override public void onPause(){active=false;closeCamera();super.onPause();}
 @Override public void onDestroy(){closeCamera();if(worker!=null)worker.quitSafely();super.onDestroy();}
 @Override public void onRequestPermissionsResult(int code,String[] permissions,int[] results){super.onRequestPermissionsResult(code,permissions,results);if(code==1&&results.length>0&&results[0]==PackageManager.PERMISSION_GRANTED){if(preview.isAvailable())openCamera();}else status.setText("Camera permission is needed to scan. Allow it in Settings → Apps → Skiff → Permissions, then try again.");}
 void closeCamera(){if(session!=null){session.close();session=null;}if(camera!=null){camera.close();camera=null;}if(reader!=null){reader.close();reader=null;}if(surface!=null){surface.release();surface=null;}opening=false;}
 void error(String text){main.post(()->{if(active)status.setText(text);});}
 void openCamera() {
  if(!active||opening||camera!=null||found||checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED)return;
  opening=true;
  try {
   CameraManager manager=(CameraManager)getSystemService(CAMERA_SERVICE);String selected=null;
   for(String id:manager.getCameraIdList()){Integer facing=manager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING);if(facing!=null&&facing==CameraCharacteristics.LENS_FACING_BACK){selected=id;break;}}
   if(selected==null)throw new Exception("No rear camera available");
   CameraCharacteristics characteristics=manager.getCameraCharacteristics(selected);
   Size[] sizes=characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP).getOutputSizes(ImageFormat.YUV_420_888);
   Size size=Arrays.stream(sizes).min(Comparator.comparingLong(s->Math.abs((long)s.getWidth()*s.getHeight()-640*480))).get();
   preview.getSurfaceTexture().setDefaultBufferSize(size.getWidth(),size.getHeight());
   reader=ImageReader.newInstance(size.getWidth(),size.getHeight(),ImageFormat.YUV_420_888,2);
   reader.setOnImageAvailableListener(source->scan(source),background);
   manager.openCamera(selected,new CameraDevice.StateCallback(){
    @Override public void onOpened(CameraDevice device){opening=false;if(!active||found){device.close();return;}camera=device;try{
     surface=new Surface(preview.getSurfaceTexture());CaptureRequest.Builder request=device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);request.addTarget(surface);request.addTarget(reader.getSurface());
     request.set(CaptureRequest.CONTROL_AF_MODE,CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE);
     device.createCaptureSession(Arrays.asList(surface,reader.getSurface()),new CameraCaptureSession.StateCallback(){
      @Override public void onConfigured(CameraCaptureSession configured){if(!active||camera!=device){configured.close();return;}session=configured;try{configured.setRepeatingRequest(request.build(),null,background);}catch(Exception e){error("Could not start camera. Close and try again.");}}
      @Override public void onConfigureFailed(CameraCaptureSession failed){error("Could not start camera. Close and try again.");}
     },background);
    }catch(Exception e){error("Could not start camera. Close and try again.");}}
    @Override public void onDisconnected(CameraDevice device){device.close();opening=false;error("Camera disconnected. Close and try again.");}
    @Override public void onError(CameraDevice device,int code){device.close();opening=false;error("Camera unavailable. Close other camera apps and try again.");}
   },main);
  }catch(Exception e){opening=false;error("Camera unavailable. Close and try again.");}
 }
 void scan(ImageReader source) {
  Image image=null;
  try {
   image=source.acquireLatestImage();if(image==null||!active||found)return;
   long now=SystemClock.elapsedRealtime();if(now-lastFrame<250)return;lastFrame=now;
   Image.Plane plane=image.getPlanes()[0];ByteBuffer buffer=plane.getBuffer();int width=image.getWidth(),height=image.getHeight();byte[] luminance=new byte[width*height];int row=plane.getRowStride(),pixel=plane.getPixelStride(),start=buffer.position();
   for(int y=0;y<height;y++)for(int x=0;x<width;x++)luminance[y*width+x]=buffer.get(start+y*row+x*pixel);
   String link=LaptopQRDecoder.decode(luminance,width,height);found=true;
   main.post(()->{if(!active)return;setResult(RESULT_OK,new Intent().putExtra("laptop",link));finish();});
  }catch(NotFoundException ignored){}catch(Exception e){error("This is not a Skiff laptop QR. Open Wireless on your Mac and scan its QR.");}finally{if(image!=null)image.close();}
 }
 @Override public void onSurfaceTextureAvailable(SurfaceTexture texture,int width,int height){openCamera();}
 @Override public void onSurfaceTextureSizeChanged(SurfaceTexture texture,int width,int height){}
 @Override public boolean onSurfaceTextureDestroyed(SurfaceTexture texture){closeCamera();return true;}
 @Override public void onSurfaceTextureUpdated(SurfaceTexture texture){}
}
