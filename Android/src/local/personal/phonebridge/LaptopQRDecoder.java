package local.personal.phonebridge;
import java.util.*;
import com.google.zxing.*;
import com.google.zxing.common.HybridBinarizer;
final class LaptopQRDecoder {
 static String decode(byte[] luminance,int width,int height)throws Exception {
  MultiFormatReader decoder=new MultiFormatReader();Map<DecodeHintType,Object> hints=new EnumMap<>(DecodeHintType.class);
  hints.put(DecodeHintType.POSSIBLE_FORMATS,Collections.singletonList(BarcodeFormat.QR_CODE));hints.put(DecodeHintType.TRY_HARDER,true);
  Result result=decoder.decode(new BinaryBitmap(new HybridBinarizer(new PlanarYUVLuminanceSource(luminance,width,height,0,0,width,height,false))),hints);
  if(result.getText().startsWith("phonebridge://pair?"))new PeerLink(result.getText());else new LaptopInvitation(result.getText());return result.getText();
 }
}
