package local.personal.skiff;

import java.io.*;
import java.math.BigInteger;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.LongSupplier;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import org.bouncycastle.crypto.agreement.srp.*;
import org.bouncycastle.crypto.digests.SHA256Digest;
import org.bouncycastle.crypto.params.SRP6GroupParameters;
import org.json.JSONObject;

final class CodePairing {
    static final int DISCOVERY_PORT = 46879;
    static final String PROTOCOL = "skiff-code-1";
    static final SRP6GroupParameters GROUP = SRP6StandardGroups.rfc5054_3072;
    static final byte[] IDENTITY = PROTOCOL.getBytes(StandardCharsets.UTF_8);
    static final SecureRandom RANDOM = new SecureRandom();

    interface Approval { boolean accept(String request, String name) throws Exception; }

    static String normalize(String input) throws IOException {
        String code = input.replace(" ", "").replace("-", "");
        if (!code.matches("[0-9]{8}")) throw new IOException("Enter the eight-digit code shown on the sharing computer.");
        return code;
    }

    static String display(String code) { return code.substring(0, 4) + " " + code.substring(4); }

    static final class Host implements AutoCloseable {
        final DesktopServer server;
        final ServerSocket listener;
        final DatagramSocket discovery;
        final Approval approval;
        final LongSupplier clock;
        final Set<Socket> sockets = ConcurrentHashMap.newKeySet();
        final ExecutorService workers = Executors.newFixedThreadPool(2);
        final Semaphore capacity = new Semaphore(2);
        private volatile boolean closed;
        private String code, generation;
        private byte[] salt;
        private BigInteger verifier;
        private long expires, attemptsSince;
        private int attempts;
        private boolean used, awaitingApproval;

        Host(DesktopServer server, Approval approval) throws Exception {
            this(server, approval, DISCOVERY_PORT, System::currentTimeMillis);
        }

        Host(DesktopServer server, Approval approval, int discoveryPort, LongSupplier clock) throws Exception {
            this.server = server; this.approval = approval; this.clock = clock;
            listener = new ServerSocket(0);
            DatagramSocket opened;
            try { opened = new DatagramSocket(discoveryPort); }
            catch (Exception error) { listener.close(); workers.shutdownNow(); throw error; }
            discovery = opened;
            renew();
            Thread announcements = new Thread(this::discover, "Skiff-code-discovery"); announcements.setDaemon(true); announcements.start();
            Thread connections = new Thread(this::listen, "Skiff-code-pairing"); connections.setDaemon(true); connections.start();
        }

        synchronized JSONObject renew() {
            String previous = code;
            do { code = String.format(Locale.ROOT, "%08d", RANDOM.nextInt(100_000_000)); } while (code.equals(previous));
            salt = new byte[32]; RANDOM.nextBytes(salt);
            SRP6VerifierGenerator generator = new SRP6VerifierGenerator();
            generator.init(GROUP, new SHA256Digest());
            verifier = generator.generateVerifier(salt, IDENTITY, code.getBytes(StandardCharsets.UTF_8));
            generation = UUID.randomUUID().toString(); expires = clock.getAsLong() + 300_000; used = false;
            return state();
        }

        synchronized JSONObject state() {
            return new JSONObject().put("code", used ? "" : display(code)).put("expires", expires);
        }

        private synchronized boolean active() { return !closed && !used && server.running && clock.getAsLong() < expires; }

        private void discover() {
            while (!closed) {
                try {
                    DatagramPacket packet = new DatagramPacket(new byte[1024], 1024); discovery.receive(packet);
                    if (!active() || !PeerLink.local(packet.getAddress().getHostAddress())) continue;
                    JSONObject request = new JSONObject(new String(packet.getData(), 0, packet.getLength(), StandardCharsets.UTF_8));
                    String nonce = request.optString("nonce");
                    if (!PROTOCOL.equals(request.optString("protocol")) || !nonce.matches("[a-f0-9]{32}")) continue;
                    byte[] response = new JSONObject().put("protocol", PROTOCOL).put("nonce", nonce).put("port", listener.getLocalPort()).toString().getBytes(StandardCharsets.UTF_8);
                    discovery.send(new DatagramPacket(response, response.length, packet.getAddress(), packet.getPort()));
                } catch (Exception ignored) { }
            }
        }

        private void listen() {
            while (!closed) {
                try {
                    Socket socket = listener.accept();
                    if (!PeerLink.local(socket.getInetAddress().getHostAddress()) || !capacity.tryAcquire()) { socket.close(); continue; }
                    sockets.add(socket);
                    try { workers.execute(() -> handle(socket)); }
                    catch (RejectedExecutionException error) { sockets.remove(socket); socket.close(); capacity.release(); }
                } catch (IOException ignored) { }
            }
        }

        private void handle(Socket socket) {
            try {
                Socket connection = socket;
                connection.setSoTimeout(10_000);
                SRP6Server exchange = new SRP6Server();
                String ticket;
                byte[] currentSalt;
                synchronized (this) {
                    if (!active()) throw new IOException("This code expired or was already used. Ask for a new code.");
                    if (clock.getAsLong() - attemptsSince >= 60_000) { attemptsSince = clock.getAsLong(); attempts = 0; }
                    if (++attempts > 12) throw new IOException("Too many pairing attempts. Wait a minute and try again.");
                    ticket = generation; currentSalt = salt.clone();
                    exchange.init(GROUP, verifier, new SHA256Digest(), RANDOM);
                }
                BigInteger publicValue = exchange.generateServerCredentials();
                write(connection, new JSONObject().put("protocol", PROTOCOL).put("id", ticket).put("salt", PeerClient.hex(currentSalt)).put("B", publicValue.toString(16)));
                JSONObject request = read(connection);
                exchange.calculateSecret(integer(request, "A", 768));
                if (!exchange.verifyClientEvidenceMessage(integer(request, "proof", 64))) throw new IOException("That code does not match. Check the eight digits and try again.");
                write(connection, new JSONObject().put("proof", exchange.calculateServerEvidenceMessage().toString(16)));
                byte[] key = sessionKey(exchange.calculateSessionKey());
                JSONObject identity = decrypt(read(connection), key, ticket);
                String name = safeName(identity.getString("name"));
                synchronized (this) {
                    if (!active() || !generation.equals(ticket) || awaitingApproval) throw new IOException("Pairing is no longer available. Ask for a new code.");
                    awaitingApproval = true;
                }
                boolean accepted;
                try { accepted = approval.accept(ticket, name); }
                finally { synchronized (this) { awaitingApproval = false; } }
                synchronized (this) {
                    if (!accepted) throw new IOException("The sharing computer declined the connection.");
                    if (!active() || !generation.equals(ticket)) throw new IOException("This code expired or was replaced. Ask for a new code.");
                    used = true;
                }
                JSONObject result = new JSONObject().put("link", server.invitation(connection.getLocalAddress().getHostAddress()));
                write(connection, encrypt(result, key, ticket));
            } catch (Exception error) {
                try { write(socket, new JSONObject().put("error", error instanceof IOException ? error.getMessage() : "Pairing failed. Try a new code.")); }
                catch (Exception ignored) { }
            } finally {
                try { socket.close(); } catch (IOException ignored) { }
                sockets.remove(socket); capacity.release();
            }
        }

        public void close() {
            closed = true; discovery.close();
            try { listener.close(); } catch (IOException ignored) { }
            for (Socket socket : sockets) try { socket.close(); } catch (IOException ignored) { }
            workers.shutdownNow();
        }
    }

    static String connect(String input, String name) throws Exception {
        String code = normalize(input);
        List<InetSocketAddress> candidates = discover();
        if (candidates.isEmpty()) throw new IOException("No sharing computer was found. Keep both laptops on the same Wi-Fi, open Share folder there, and allow Skiff on the private network.");
        IOException last = new IOException("The code did not match any sharing computer. Check it or ask for a new code.");
        for (InetSocketAddress address : candidates) {
            try { return connect(address, code, name); }
            catch (IOException error) { last = error; }
        }
        throw last;
    }

    static List<InetSocketAddress> discover() throws Exception {
        LinkedHashSet<InetSocketAddress> found = new LinkedHashSet<>();
        String nonce = UUID.randomUUID().toString().replace("-", "");
        byte[] request = new JSONObject().put("protocol", PROTOCOL).put("nonce", nonce).toString().getBytes(StandardCharsets.UTF_8);
        Set<InetAddress> broadcasts = new HashSet<>(); broadcasts.add(InetAddress.getByName("255.255.255.255")); broadcasts.add(InetAddress.getLoopbackAddress());
        for (NetworkInterface network : Collections.list(NetworkInterface.getNetworkInterfaces())) if (network.isUp()) {
            for (InterfaceAddress address : network.getInterfaceAddresses()) if (address.getAddress() instanceof Inet4Address && PeerLink.local(address.getAddress().getHostAddress())) {
                broadcasts.add(address.getAddress()); if (address.getBroadcast() != null) broadcasts.add(address.getBroadcast());
            }
        }
        try (DatagramSocket socket = new DatagramSocket()) {
            socket.setBroadcast(true); socket.setSoTimeout(250);
            long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3), nextSend = 0;
            while (System.nanoTime() < deadline) {
                if (System.nanoTime() >= nextSend) {
                    for (InetAddress address : broadcasts) try { socket.send(new DatagramPacket(request, request.length, address, DISCOVERY_PORT)); } catch (IOException ignored) { }
                    nextSend = System.nanoTime() + TimeUnit.SECONDS.toNanos(1);
                }
                try {
                    DatagramPacket packet = new DatagramPacket(new byte[1024], 1024); socket.receive(packet);
                    if (!PeerLink.local(packet.getAddress().getHostAddress())) continue;
                    JSONObject reply = new JSONObject(new String(packet.getData(), 0, packet.getLength(), StandardCharsets.UTF_8));
                    int port = reply.optInt("port");
                    if (PROTOCOL.equals(reply.optString("protocol")) && nonce.equals(reply.optString("nonce")) && port >= 1024 && port <= 65535 && found.size() < 8) found.add(new InetSocketAddress(packet.getAddress(), port));
                } catch (SocketTimeoutException ignored) { }
                catch (org.json.JSONException ignored) { }
            }
        }
        return new ArrayList<>(found);
    }

    static String connect(InetSocketAddress address, String input, String name) throws Exception {
        String code = normalize(input);
        if (!PeerLink.local(address.getAddress().getHostAddress())) throw new IOException("Pairing requires a local network.");
        try (Socket socket = new Socket()) {
            socket.connect(address, 3000); socket.setSoTimeout(10_000);
            JSONObject hello = read(socket);
            if (!PROTOCOL.equals(hello.getString("protocol"))) throw new IOException("Unsupported pairing protocol.");
            String ticket = hello.getString("id");
            if (!ticket.matches("[a-f0-9-]{36}")) throw new IOException("Invalid pairing session.");
            SRP6Client exchange = new SRP6Client(); exchange.init(GROUP, new SHA256Digest(), RANDOM);
            BigInteger publicValue = exchange.generateClientCredentials(bytes(hello.getString("salt"), 32), IDENTITY, code.getBytes(StandardCharsets.UTF_8));
            exchange.calculateSecret(integer(hello, "B", 768));
            write(socket, new JSONObject().put("A", publicValue.toString(16)).put("proof", exchange.calculateClientEvidenceMessage().toString(16)));
            if (!exchange.verifyServerEvidenceMessage(integer(read(socket), "proof", 64))) throw new IOException("The sharing computer did not prove it knows that code.");
            byte[] key = sessionKey(exchange.calculateSessionKey());
            write(socket, encrypt(new JSONObject().put("name", safeName(name)), key, ticket));
            socket.setSoTimeout(65_000);
            JSONObject result = decrypt(read(socket), key, ticket);
            String link = result.getString("link");
            if (!new PeerLink(link).host.equals(address.getAddress().getHostAddress())) throw new IOException("The paired computer returned a different network address.");
            return link;
        }
    }

    static String safeName(String name) throws IOException {
        if (name == null || name.isBlank() || name.length() > 80 || name.chars().anyMatch(Character::isISOControl)) throw new IOException("Invalid computer name.");
        return name;
    }

    static JSONObject read(Socket socket) throws IOException {
        DataInputStream input = new DataInputStream(socket.getInputStream());
        int length = input.readInt();
        if (length < 2 || length > 4096) throw new IOException("Invalid pairing message.");
        byte[] data = new byte[length]; input.readFully(data);
        try {
            JSONObject value = new JSONObject(new String(data, StandardCharsets.UTF_8));
            if (value.has("error")) throw new IOException(value.getString("error"));
            return value;
        } catch (org.json.JSONException error) { throw new IOException("Invalid pairing message.", error); }
    }

    static void write(Socket socket, JSONObject message) throws IOException {
        byte[] data = message.toString().getBytes(StandardCharsets.UTF_8);
        DataOutputStream output = new DataOutputStream(socket.getOutputStream()); output.writeInt(data.length); output.write(data); output.flush();
    }

    static BigInteger integer(JSONObject message, String key, int maximum) throws IOException {
        String value = message.getString(key);
        if (value.isEmpty() || value.length() > maximum || !value.matches("[a-f0-9]+")) throw new IOException("Invalid pairing proof.");
        return new BigInteger(value, 16);
    }

    static byte[] bytes(String value, int length) throws IOException {
        if (value.length() != length * 2 || !value.matches("[a-f0-9]+")) throw new IOException("Invalid pairing data.");
        return HexFormat.of().parseHex(value);
    }

    static byte[] sessionKey(BigInteger key) throws Exception { return MessageDigest.getInstance("SHA-256").digest(key.toByteArray()); }

    static JSONObject encrypt(JSONObject value, byte[] key, String ticket) throws Exception {
        byte[] nonce = new byte[12]; RANDOM.nextBytes(nonce);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding"); cipher.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce)); cipher.updateAAD(ticket.getBytes(StandardCharsets.UTF_8));
        return new JSONObject().put("nonce", PeerClient.hex(nonce)).put("data", Base64.getEncoder().encodeToString(cipher.doFinal(value.toString().getBytes(StandardCharsets.UTF_8))));
    }

    static JSONObject decrypt(JSONObject value, byte[] key, String ticket) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding"); cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, bytes(value.getString("nonce"), 12))); cipher.updateAAD(ticket.getBytes(StandardCharsets.UTF_8));
        return new JSONObject(new String(cipher.doFinal(Base64.getDecoder().decode(value.getString("data"))), StandardCharsets.UTF_8));
    }
}
