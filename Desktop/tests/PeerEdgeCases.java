package local.personal.skiff;

import java.io.BufferedOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Comparator;
import java.util.Random;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;

public final class PeerEdgeCases {
    private static int assertions;
    private static final long LARGE_SIZE = 128L * 1024 * 1024;

    private interface Operation { void run() throws Exception; }

    private static void require(boolean condition, String message) {
        assertions++;
        if (!condition) throw new AssertionError(message);
    }

    private static void rejects(Operation operation, String message) throws Exception {
        try {
            operation.run();
        } catch (IOException expected) {
            require(expected.getMessage() != null, "Failure must have an explanation");
            return;
        }
        throw new AssertionError(message);
    }

    public static void main(String[] arguments) throws Exception {
        Path base = Files.createTempDirectory("skiff-edge-tests-");
        try {
            largeTransferWithServerDrops(base);
            filenameRoundTrips(base);
            folderResumeReconciles(base);
            System.out.println("PASS " + assertions + " edge assertions: 128 MiB upload/download, "
                    + "server-drop recovery, byte-range resume, filename boundaries, folder resume reconciliation and cleanup");
        } finally {
            try (Stream<Path> paths = Files.walk(base)) {
                for (Path path : (Iterable<Path>) paths.sorted(Comparator.reverseOrder())::iterator) {
                    Files.delete(path);
                }
            }
        }
    }

    private static void stop(DesktopServer server) throws InterruptedException {
        server.close();
        require(server.workers.awaitTermination(10, TimeUnit.SECONDS), "Server workers failed to stop");
    }

    private static void largeTransferWithServerDrops(Path base) throws Exception {
        File shared = Files.createDirectory(base.resolve("large-shared")).toFile();
        File identity = base.resolve("large-identity").toFile();
        File source = base.resolve("large-source.bin").toFile();
        byte[] block = new byte[256 * 1024];
        Random random = new Random(7345);
        try (OutputStream output = new BufferedOutputStream(Files.newOutputStream(source.toPath()))) {
            for (long written = 0; written < LARGE_SIZE; written += block.length) {
                random.nextBytes(block);
                output.write(block);
            }
        }
        String expectedHash = PeerClient.digest(source);
        DesktopServer first = DesktopServer.start(shared, identity);
        String firstLink = first.invitation("127.0.0.1");
        boolean[] uploadDropped = {false};
        long[] uploadProgress = {0};
        try (PeerClient client = new PeerClient(firstLink)) {
            rejects(() -> client.upload(source, "/sdcard/large.bin", (copied, total) -> {
                uploadProgress[0] = copied;
                if (!uploadDropped[0] && copied >= 4 * 1024 * 1024) {
                    uploadDropped[0] = true;
                    first.close();
                }
            }), "Upload succeeded after the server dropped its active sockets");
        } finally {
            stop(first);
        }
        require(uploadDropped[0] && uploadProgress[0] < LARGE_SIZE, "Upload did not drop mid-file");
        require(!new File(shared, "large.bin").exists(), "Failed upload published partial content");
        require(expectedHash.equals(PeerClient.digest(source)), "Upload failure changed the source");

        DesktopServer second = DesktopServer.start(shared, identity);
        String secondLink = second.invitation("127.0.0.1");
        File target = base.resolve("large-download.bin").toFile();
        File recovery = base.resolve("large-recovery").toFile();
        long[] uploadOffset = {-1};
        boolean[] downloadDropped = {false};
        long[] downloadProgress = {0};
        try (PeerClient client = new PeerClient(secondLink)) {
            require(first.pin.equals(second.pin), "Restart changed pinned identity");
            require(!first.token.equals(second.token), "Restart reused bearer token");
            client.upload(source, "/sdcard/large.bin", (copied, total) -> {
                if (uploadOffset[0] < 0) uploadOffset[0] = copied;
            });
            require(uploadOffset[0] > 0 && uploadOffset[0] < LARGE_SIZE, "Upload did not resume partial bytes");
            require(expectedHash.equals(PeerClient.digest(new File(shared, "large.bin"))), "Resumed upload hash mismatch");
            rejects(() -> client.download("/sdcard/large.bin", target, recovery, (copied, total) -> {
                downloadProgress[0] = copied;
                if (!downloadDropped[0] && copied >= 4 * 1024 * 1024) {
                    downloadDropped[0] = true;
                    second.close();
                }
            }), "Download succeeded after the server dropped its active sockets");
        } finally {
            stop(second);
        }
        require(downloadDropped[0] && downloadProgress[0] < LARGE_SIZE, "Download did not drop mid-file");
        require(!target.exists(), "Failed download published partial content");
        try (Stream<Path> paths = Files.list(recovery.toPath())) {
            require(paths.anyMatch(path -> path.getFileName().toString().endsWith(".json")),
                    "Early EOF deleted the recovery journal instead of preserving partial bytes; received=" + downloadProgress[0]);
        }
        DesktopServer third = DesktopServer.start(shared, identity);
        String thirdLink = third.invitation("127.0.0.1");
        long[] downloadOffset = {-1};
        try (PeerClient client = new PeerClient(thirdLink)) {
            client.download("/sdcard/large.bin", target, recovery, (copied, total) -> {
                if (downloadOffset[0] < 0) downloadOffset[0] = copied;
            });
            require(downloadOffset[0] > 0 && downloadOffset[0] < LARGE_SIZE, "Download did not resume partial bytes");
            require(target.length() == LARGE_SIZE, "Completed download length mismatch");
            require(expectedHash.equals(PeerClient.digest(target)), "Resumed download hash mismatch");
            try (Stream<Path> paths = Files.list(recovery.toPath())) {
                require(paths.count() == 0, "Completed download retained recovery journal");
            }
            require(client.entries("list", "/sdcard").length() == 1, "Completed upload retained visible staging files");
            File corruptTarget = base.resolve("corrupt-download.bin").toFile();
            File corruptRecovery = base.resolve("corrupt-recovery").toFile();
            try (PeerClient interrupted = new PeerClient(thirdLink)) {
                rejects(() -> interrupted.download("/sdcard/large.bin", corruptTarget, corruptRecovery, (copied, total) -> {
                    if (copied >= 4 * 1024 * 1024) interrupted.cancel();
                }), "Corruption fixture was not interrupted");
            }
            Path partial;
            try (Stream<Path> paths = Files.list(base)) {
                partial = paths.filter(path -> path.getFileName().toString().startsWith(".skiff-")
                        && path.getFileName().toString().endsWith(".partial")).findFirst()
                        .orElseThrow(() -> new AssertionError("Interrupted download lost its partial fixture"));
            }
            try (RandomAccessFile file = new RandomAccessFile(partial.toFile(), "rw")) {
                int originalByte = file.readUnsignedByte();
                file.seek(0);
                file.writeByte(originalByte ^ 0xff);
            }
            rejects(() -> client.download("/sdcard/large.bin", corruptTarget, corruptRecovery, null),
                    "Corrupt resumed content was accepted");
            require(!corruptTarget.exists() && !Files.exists(partial), "Corrupt bytes were published or retained");
            try (Stream<Path> paths = Files.list(corruptRecovery.toPath())) {
                require(paths.count() == 0, "Corrupt download retained its recovery journal");
            }
            client.download("/sdcard/large.bin", corruptTarget, corruptRecovery, null);
            require(expectedHash.equals(PeerClient.digest(corruptTarget)), "Fresh retry after corruption failed");
            System.out.println("128 MiB recovery offsets: upload=" + uploadOffset[0] + ", download=" + downloadOffset[0]);
        } finally {
            stop(third);
        }
        try (PeerClient stopped = new PeerClient(thirdLink)) {
            rejects(stopped::info, "Stopped server accepted new connections");
        }
    }

    /** Builds 0-empty/, a.txt, b.txt, sub/c.txt; copy order follows those names. */
    private static void album(File folder) throws IOException {
        Files.createDirectories(folder.toPath().resolve("0-empty"));
        Files.createDirectories(folder.toPath().resolve("sub"));
        Files.write(folder.toPath().resolve("a.txt"), new byte[4096]);
        Files.write(folder.toPath().resolve("b.txt"), "original b".getBytes("UTF-8"));
        Files.write(folder.toPath().resolve("sub/c.txt"), "c".getBytes("UTF-8"));
    }

    /** Progress that cancels as c.txt starts: the second report at or past a.txt + b.txt. */
    private static PeerClient.Progress stopBeforeC(PeerClient client, long threshold) {
        int[] seen = {0};
        return (copied, total) -> { if (copied >= threshold && ++seen[0] == 2) client.cancel(); };
    }

    private static boolean same(File a, File b) throws Exception {
        return a.isFile() && b.isFile() && PeerClient.digest(a).equals(PeerClient.digest(b));
    }

    private static void folderResumeReconciles(Path base) throws Exception {
        File shared = Files.createDirectory(base.resolve("resume-shared")).toFile();
        File identity = base.resolve("resume-identity").toFile();
        File recovery = base.resolve("resume-recovery").toFile();
        File localRoot = Files.createDirectory(base.resolve("resume-local")).toFile();
        long threshold = 4096 + "original b".length();
        DesktopServer server = DesktopServer.start(shared, identity);
        String link = server.invitation("127.0.0.1");
        try {
            // Upload: interrupt after a and b, then change the source and damage the destination.
            File source = new File(localRoot, "Album");
            album(source);
            try (PeerClient client = new PeerClient(link)) {
                rejects(() -> new PeerTransfers(client, recovery).upload(source, "/sdcard", stopBeforeC(client, threshold)),
                        "Upload fixture was not interrupted");
            }
            File remote = new File(shared, "Album");
            require(new File(remote, "a.txt").isFile() && new File(remote, "0-empty").isDirectory(), "Interrupted upload fixture incomplete");
            require(!new File(remote, "sub/c.txt").exists(), "Upload was not interrupted before c.txt");
            Files.delete(source.toPath().resolve("a.txt"));
            Files.write(source.toPath().resolve("b.txt"), "changed b, longer".getBytes("UTF-8"));
            Files.delete(remote.toPath().resolve("0-empty"));
            try (PeerClient client = new PeerClient(link)) {
                new PeerTransfers(client, recovery).upload(source, "/sdcard", null);
            }
            require(!new File(remote, "a.txt").exists(), "Resumed upload kept a file removed from the source");
            require(new File(remote, "0-empty").isDirectory(), "Resumed upload did not restore a deleted empty folder");
            require(same(new File(source, "b.txt"), new File(remote, "b.txt")), "Resumed upload kept an outdated copy");
            require(same(new File(source, "sub/c.txt"), new File(remote, "sub/c.txt")), "Resumed upload missed c.txt");
            require(!new File(recovery, "jobs").exists() || new File(recovery, "jobs").list().length == 0, "Upload journal retained");

            // Foreign content at the destination is never deleted and blocks completion.
            File source2 = new File(localRoot, "Album2");
            album(source2);
            try (PeerClient client = new PeerClient(link)) {
                rejects(() -> new PeerTransfers(client, recovery).upload(source2, "/sdcard", stopBeforeC(client, threshold)),
                        "Second upload fixture was not interrupted");
            }
            File foreign = new File(shared, "Album2/foreign.txt");
            Files.write(foreign.toPath(), "keep me".getBytes("UTF-8"));
            try (PeerClient client = new PeerClient(link)) {
                rejects(() -> new PeerTransfers(client, recovery).upload(source2, "/sdcard", null),
                        "Resume accepted a destination holding items Skiff did not copy");
            }
            require(foreign.isFile(), "Resume deleted content Skiff did not copy");
            Files.delete(foreign.toPath());
            try (PeerClient client = new PeerClient(link)) {
                new PeerTransfers(client, recovery).upload(source2, "/sdcard", null);
            }
            require(same(new File(source2, "sub/c.txt"), new File(shared, "Album2/sub/c.txt")), "Upload did not finish after foreign item removed");

            // Download: interrupt after a and b, then change the source and damage the destination.
            File served = new File(shared, "Served");
            album(served);
            File downloads = Files.createDirectory(base.resolve("resume-downloads")).toFile();
            try (PeerClient client = new PeerClient(link)) {
                rejects(() -> new PeerTransfers(client, recovery).download("/sdcard/Served", downloads, stopBeforeC(client, threshold)),
                        "Download fixture was not interrupted");
            }
            File local = new File(downloads, "Served");
            require(new File(local, "a.txt").isFile() && new File(local, "0-empty").isDirectory(), "Interrupted download fixture incomplete");
            require(!new File(local, "sub/c.txt").exists(), "Download was not interrupted before c.txt");
            Files.delete(served.toPath().resolve("a.txt"));
            Files.write(served.toPath().resolve("b.txt"), "changed b, longer".getBytes("UTF-8"));
            Files.delete(local.toPath().resolve("0-empty"));
            try (PeerClient client = new PeerClient(link)) {
                new PeerTransfers(client, recovery).download("/sdcard/Served", downloads, null);
            }
            require(!new File(local, "a.txt").exists(), "Resumed download kept a file removed from the source");
            require(new File(local, "0-empty").isDirectory(), "Resumed download did not restore a deleted empty folder");
            require(same(new File(served, "b.txt"), new File(local, "b.txt")), "Resumed download kept an outdated copy");
            require(same(new File(served, "sub/c.txt"), new File(local, "sub/c.txt")), "Resumed download missed c.txt");
            try (Stream<Path> paths = Files.walk(local.toPath())) {
                require(paths.noneMatch(p -> p.getFileName().toString().startsWith(".skiff-")), "Download left staged files behind");
            }
        } finally {
            stop(server);
        }
    }

    private static void filenameRoundTrips(Path base) throws Exception {
        File shared = Files.createDirectory(base.resolve("names-shared")).toFile();
        File source = Files.createDirectory(base.resolve("names-source")).toFile();
        File downloads = Files.createDirectory(base.resolve("names-downloads")).toFile();
        File folder = new File(source, "Name boundaries");
        Files.createDirectories(folder.toPath().resolve("empty/nested"));
        String[] names = {
            "space name.txt", "friend's photo.txt", "quote\"file.txt", "$HOME;$(not-a-command).txt",
            "--leading-dash", ".hidden", "percent%&plus+hash#.txt", "a".repeat(200) + ".txt",
            "caf\u00e9-\u7167\u7247-\ud83d\udcf7.txt", "zero.bin"
        };
        for (int index = 0; index < names.length; index++) {
            Files.write(new File(folder, names[index]).toPath(), index == names.length - 1 ? new byte[0] : new byte[]{(byte) index, 42});
        }
        DesktopServer server = DesktopServer.start(shared, base.resolve("names-identity").toFile());
        try (PeerClient client = new PeerClient(server.invitation("127.0.0.1"))) {
            PeerTransfers transfers = new PeerTransfers(client, base.resolve("names-recovery").toFile());
            transfers.upload(folder, "/sdcard", null);
            transfers.download("/sdcard/Name boundaries", downloads, null);
            require(new File(downloads, "Name boundaries/empty/nested").isDirectory(), "Nested empty folder lost");
            for (String name : names) {
                File original = new File(folder, name);
                File copied = new File(downloads, "Name boundaries/" + name);
                require(copied.isFile(), "Filename failed round trip: " + name);
                require(PeerClient.digest(original).equals(PeerClient.digest(copied)), "Filename payload mismatch: " + name);
            }
            String oldOS = System.getProperty("os.name");
            System.setProperty("os.name", "Windows 11");
            try {
                for (String invalid : new String[]{"CON.txt", "NUL", "COM1.log", "LPT9", "trailing.", "trailing ", "a:b", "a?b", "a\tb", "a\nb"}) {
                    rejects(() -> PeerTransfers.validateName(invalid), "Invalid Windows filename accepted: " + invalid);
                }
                PeerTransfers.validateName("valid unicode \u7167\u7247.txt");
                require(true, "Valid Windows Unicode filename refused");
            } finally {
                System.setProperty("os.name", oldOS);
            }
        } finally {
            stop(server);
        }
    }
}
