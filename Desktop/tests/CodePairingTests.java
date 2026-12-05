package local.personal.skiff;

import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import org.json.JSONObject;

public final class CodePairingTests {
    private static int assertions;
    private interface Operation { void run() throws Exception; }
    private static void require(boolean value, String message) { assertions++; if (!value) throw new AssertionError(message); }
    private static void rejects(Operation action, String message) throws Exception {
        try { action.run(); } catch (Exception expected) { assertions++; return; }
        throw new AssertionError(message);
    }

    public static void main(String[] arguments) throws Exception {
        require(CodePairing.normalize("0123 4567").equals("01234567"), "Leading zeros lost");
        require(CodePairing.normalize("0123-4567").equals("01234567"), "Grouped code rejected");
        for (String value : new String[]{"", "1234567", "123456789", "abcdefgh", "１２３４５６７８", "1234\n5678"}) rejects(() -> CodePairing.normalize(value), "Invalid code accepted");
        Path root = Files.createTempDirectory("skiff-code-tests-");
        DesktopServer server = null;
        try {
            File shared = Files.createDirectory(root.resolve("shared")).toFile();
            server = DesktopServer.start(shared, root.resolve("identity").toFile(), new SharePermissions(true, true, false));
            AtomicLong clock = new AtomicLong(System.currentTimeMillis());
            AtomicInteger prompts = new AtomicInteger(); AtomicBoolean allow = new AtomicBoolean(false);
            try (CodePairing.Host host = new CodePairing.Host(server, (request, name) -> { prompts.incrementAndGet(); require(name.equals("Test laptop"), "Requester name changed"); return allow.get(); }, 0, clock::get)) {
                InetSocketAddress address = new InetSocketAddress("127.0.0.1", host.listener.getLocalPort());
                String initial = host.state().getString("code");
                require(initial.matches("[0-9]{4} [0-9]{4}"), "Code is not eight digits");
                String wrong = CodePairing.normalize(initial).equals("00000000") ? "11111111" : "00000000";
                rejects(() -> CodePairing.connect(address, wrong, "Test laptop"), "Wrong code accepted");
                require(prompts.get() == 0, "Wrong code prompted owner");
                rejects(() -> CodePairing.connect(address, initial, "Test laptop"), "Declined pairing accepted");
                require(prompts.get() == 1, "Owner was not asked");
                require(host.state().getString("code").equals(initial), "Declined request consumed code");
                allow.set(true);
                String link = CodePairing.connect(address, initial, "Test laptop");
                require(new PeerLink(link).pin.equals(server.pin), "Certificate pin changed");
                require(new PeerLink(link).token.equals(server.token), "Bearer credential changed");
                try (PeerClient client = new PeerClient(link)) {
                    require(!client.info().getJSONArray("permissions").toString().contains("delete"), "Pairing expanded permissions");
                    File source = root.resolve("roundtrip.bin").toFile(); Files.write(source.toPath(), new byte[64 * 1024]);
                    client.upload(source, "/sdcard/roundtrip.bin", null);
                    File received = root.resolve("received.bin").toFile();
                    client.download("/sdcard/roundtrip.bin", received, root.resolve("recovery").toFile(), null);
                    require(PeerClient.digest(source).equals(PeerClient.digest(received)), "Transfer after code pairing failed");
                }
                require(host.state().getString("code").isEmpty(), "Used code is still displayed");
                rejects(() -> CodePairing.connect(address, initial, "Test laptop"), "Used code accepted");
                String renewed = host.renew().getString("code"); require(!renewed.equals(initial), "Code was not renewed");
                rejects(() -> CodePairing.connect(address, initial, "Test laptop"), "Replaced code accepted");
                clock.addAndGet(300_001);
                rejects(() -> CodePairing.connect(address, renewed, "Test laptop"), "Expired code accepted");
                String fresh = host.renew().getString("code");
                require(CodePairing.connect(address, fresh, "Test laptop").startsWith("skiff://pair?"), "Renewal after expiry failed");
            }
            AtomicInteger ratePrompts = new AtomicInteger();
            try (CodePairing.Host host = new CodePairing.Host(server, (request, name) -> { ratePrompts.incrementAndGet(); return true; }, 0, clock::get)) {
                InetSocketAddress address = new InetSocketAddress("127.0.0.1", host.listener.getLocalPort());
                String code = host.state().getString("code");
                String wrong = CodePairing.normalize(code).equals("00000000") ? "11111111" : "00000000";
                for (int attempt = 0; attempt < 12; attempt++) rejects(() -> CodePairing.connect(address, wrong, "Test laptop"), "Wrong code accepted");
                rejects(() -> CodePairing.connect(address, code, "Test laptop"), "Attempt limit bypassed");
                require(ratePrompts.get() == 0, "Unauthenticated request reached approval");
                clock.addAndGet(60_001);
                require(CodePairing.connect(address, code, "Test laptop").startsWith("skiff://pair?"), "Attempt limit never recovered");
            }
            CountDownLatch pending = new CountDownLatch(1), approve = new CountDownLatch(1);
            ExecutorService connecting = Executors.newSingleThreadExecutor();
            try (CodePairing.Host host = new CodePairing.Host(server, (request, name) -> { pending.countDown(); return approve.await(5, TimeUnit.SECONDS); }, 0, clock::get)) {
                InetSocketAddress address = new InetSocketAddress("127.0.0.1", host.listener.getLocalPort());
                String code = host.state().getString("code");
                Future<String> first = connecting.submit(() -> CodePairing.connect(address, code, "Test laptop"));
                require(pending.await(5, TimeUnit.SECONDS), "Approval was not requested");
                rejects(() -> CodePairing.connect(address, code, "Other laptop"), "Concurrent request bypassed pending approval");
                host.renew(); approve.countDown();
                rejects(() -> first.get(5, TimeUnit.SECONDS), "Renewed code left an older approval valid");
            } finally { approve.countDown(); connecting.shutdownNow(); }
            try (CodePairing.Host host = new CodePairing.Host(server, (request, name) -> true)) {
                List<InetSocketAddress> found = CodePairing.discover();
                require(found.stream().anyMatch(address -> address.getPort() == host.listener.getLocalPort()), "Local discovery did not find the sharing computer");
                String code = host.state().getString("code");
                require(CodePairing.connect(code, "Test laptop").startsWith("skiff://pair?"), "Discovery and code resolution failed");
            }
            System.out.println("PASS " + assertions + " code-pairing assertions: local discovery, authenticated code exchange, host approval, expiry, renewal, single use, throttling and pinned-TLS file exchange");
        } finally {
            if (server != null) { server.close(); server.workers.awaitTermination(5, TimeUnit.SECONDS); }
            try (var paths = Files.walk(root)) { for (Path path : paths.sorted(Comparator.reverseOrder()).toList()) Files.deleteIfExists(path); }
        }
    }
}
