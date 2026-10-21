package local.personal.phonebridge;

import java.io.IOException;
import org.json.JSONArray;

final class SharePermissions {
    final boolean read;
    final boolean write;
    final boolean delete;

    SharePermissions(boolean read, boolean write, boolean delete) {
        this.read = read;
        this.write = write;
        this.delete = delete;
    }

    static SharePermissions fullAccess() {
        return new SharePermissions(true, true, true);
    }

    JSONArray json() {
        JSONArray values = new JSONArray();
        if (read) values.put("read");
        if (write) values.put("write");
        if (delete) values.put("delete");
        return values;
    }

    void authorize(String endpoint, String method) throws IOException {
        if (endpoint.equals("/v1/info")) return;
        boolean mutation = endpoint.equals("/v1/mkdir") && method.equals("POST")
            || endpoint.equals("/v1/upload-status") && method.equals("GET")
            || endpoint.equals("/v1/file") && method.equals("PUT");
        boolean removal = endpoint.equals("/v1/delete") && method.equals("POST");
        if (removal && !delete) throw new IOException("This share does not allow permanent deletion");
        if (mutation && !write) throw new IOException("This share is read only");
        if (!mutation && !removal && !read) throw new IOException("This share does not allow browsing");
    }
}
