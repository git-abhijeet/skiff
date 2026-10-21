package local.personal.phonebridge;

import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

final class BridgeHttp {
    private BridgeHttp() {}

    static String line(InputStream input) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        int value;
        while ((value = input.read()) != -1) {
            if (value == '\n') return bytes.toString("UTF-8").replace("\r", "");
            bytes.write(value);
            if (bytes.size() > 8192) throw new IOException("Header too long");
        }
        throw new EOFException();
    }

    static void reply(OutputStream output, int code, String type, byte[] data) throws IOException {
        headers(output, code, type, data.length);
        output.write(data);
        output.flush();
    }

    static void headers(OutputStream output, int code, String type, long size) throws IOException {
        String response = "HTTP/1.1 " + code + " " + (code == 200 ? "OK" : "Error")
            + "\r\nContent-Type: " + type
            + "\r\nContent-Length: " + size
            + "\r\nConnection: " + (code == 200 ? "keep-alive" : "close")
            + "\r\nKeep-Alive: timeout=3, max=128\r\n\r\n";
        output.write(response.getBytes("UTF-8"));
    }
}
