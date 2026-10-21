import XCTest
@testable import PhoneBridge

final class WirelessTests: XCTestCase {
    let token = String(repeating: "a", count: 64)
    let pin = String(repeating: "b", count: 64)
    func testAndroidRuntimeWithKeystoreCertificate() async throws {
        guard let path = ProcessInfo.processInfo.environment["PHONEBRIDGE_ANDROID_PAIRING_FILE"] else { throw XCTSkip("Opt in with a disposable emulator pairing fixture.") }
        let pairing = try WirelessPairing(link: String(contentsOfFile: path))
        let client = WirelessClient(pairing); defer { client.close() }
        let info = try await Task.detached { try client.info() }.value
        XCTAssertFalse(info.storages.isEmpty)
        let tree = try await Task.detached { try client.entries("tree", "/sdcard/Download/PhoneBridge-emulator-fixture") }.value
        XCTAssertTrue(tree.contains { $0.path.hasSuffix("photo.jpg") && $0.size == 5 })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = CommandRunner()
        _ = try await Task.detached { try runner.run(pairing.executable, ["pull", "-a", "/sdcard/Download/PhoneBridge-emulator-fixture", root.path]) }.value
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("PhoneBridge-emulator-fixture/photo.jpg")), Data([1,2,3,4,5]))
        for i in 0..<100 { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("PhoneBridge-emulator-fixture/small-\(i).bin")), Data(repeating: UInt8(i), count: 4096)) }
        let upload = root.appendingPathComponent("Mac-upload-test.txt"); try Data("from Mac".utf8).write(to: upload)
        _ = try await Task.detached { try runner.run(pairing.executable, ["push", upload.path, "/sdcard/Download/PhoneBridge-emulator-fixture/"]) }.value
        let copied = try await Task.detached { try client.request("file", path: "/sdcard/Download/PhoneBridge-emulator-fixture/Mac-upload-test.txt") }.value
        XCTAssertEqual(String(data: copied, encoding: .utf8), "from Mac")
        _ = try await Task.detached { try runner.run(pairing.executable, ["shell", "rm -r -- '/sdcard/Download/PhoneBridge-emulator-fixture/Mac-upload-test.txt'"]) }.value
    }
    func testPairingValidationAndRoundTrip() throws {
        let link = "phonebridge://pair?host=192.168.43.1&port=43210&token=\(token)&pin=\(pin)"
        let config = try WirelessPairing(link: link)
        XCTAssertEqual(try WirelessPairing(link: config.executable), config)
        XCTAssertThrowsError(try WirelessPairing(link: link.replacingOccurrences(of: "192.168.43.1", with: "8.8.8.8")))
        XCTAssertThrowsError(try WirelessPairing(link: link.replacingOccurrences(of: "port=43210", with: "port=0")))
        XCTAssertThrowsError(try WirelessPairing(link: link.replacingOccurrences(of: token, with: "short")))
        XCTAssertThrowsError(try WirelessPairing(link: "https://example.com"))
    }
    func testWirelessPathsAndFractionalByteProgress() throws {
        let path = "/sdcard/My friend's photos/$HOME; test"
        XCTAssertEqual(try WirelessClient.firstQuotedPath("find \(shellQuote(path)) -type f -exec stat -c %s {} +"), path)
        XCTAssertEqual(try WirelessClient.relative("/sdcard/a/b/c", under: "/sdcard/a"), "b/c")
        XCTAssertThrowsError(try WirelessClient.relative("/sdcard/ab/c", under: "/sdcard/a"))
        XCTAssertThrowsError(try WirelessClient.relative("/sdcard/a/../private", under: "/sdcard/a"))
        var parser = TransferProgressParser()
        XCTAssertEqual(parser.consume("[12.345%]"), 0.12345)
    }
    func testEncryptedAndroidServerTransfersAndGuards() async throws {
        guard let java = ProcessInfo.processInfo.environment["PHONEBRIDGE_TEST_JAVA"],
              let tools = ProcessInfo.processInfo.environment["PHONEBRIDGE_ANDROID_TOOLS"] else {
            throw XCTSkip("Set PHONEBRIDGE_TEST_JAVA and PHONEBRIDGE_ANDROID_TOOLS to run the Android-server TLS integration check.")
        }
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let server = Process(); server.executableURL = URL(fileURLWithPath: java)
        let classpath = [
            project.appendingPathComponent("Android/build/server-tests").path,
            URL(fileURLWithPath: tools).appendingPathComponent("json.jar").path,
            URL(fileURLWithPath: tools).appendingPathComponent("zxing.jar").path
        ].joined(separator: ":")
        server.arguments = ["-cp", classpath, "local.personal.phonebridge.FixtureServer", project.appendingPathComponent("Android/build/fixture.p12").path, root.path]
        server.standardOutput = Pipe(); server.standardError = Pipe(); try server.run()
        defer { stopTestProcess(server); try? FileManager.default.removeItem(at: root) }
        let linkFile = root.appendingPathComponent("pairing.txt")
        for _ in 0..<500 { if let text = try? String(contentsOf: linkFile), (try? WirelessPairing(link: text)) != nil { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let pairing = try WirelessPairing(link: String(contentsOf: linkFile))
        let internalRoot = root.appendingPathComponent("internal")
        let photos = internalRoot.appendingPathComponent("friend's photos")
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 128*1024).write(to: photos.appendingPathComponent("nested/photo.jpg"))
        try Data(repeating: 8, count: 1024).write(to: photos.appendingPathComponent(".hidden"))
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("empty"), withIntermediateDirectories: true)
        let runner = CommandRunner()
        let client = WirelessClient(pairing); defer { client.close() }
        // Many small files expose connection setup overhead that a single large file hides.
        let batch = internalRoot.appendingPathComponent("small-file-batch")
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        for i in 0..<100 { try Data(repeating: UInt8(i), count: 4096).write(to: batch.appendingPathComponent("file-\(i).bin")) }
        let batchDestination = root.appendingPathComponent("batch-downloads")
        try FileManager.default.createDirectory(at: batchDestination, withIntermediateDirectories: true)
        let batchStart = ProcessInfo.processInfo.systemUptime
        _ = try await Task.detached { try runner.run(pairing.executable, ["pull", "-a", "/sdcard/small-file-batch", batchDestination.path]) }.value
        let batchTime = ProcessInfo.processInfo.systemUptime - batchStart
        let connections = Int(try String(contentsOf: root.appendingPathComponent("connections.txt"))) ?? 0
        print(String(format: "Small-file fixture: 100 × 4 KB, %.3f seconds, %d connections", batchTime, connections))
        if ProcessInfo.processInfo.environment["PHONEBRIDGE_BASELINE"] == nil { XCTAssertLessThanOrEqual(connections, PeerRuntime.available ? 3 : 2, "Reuse TLS across the additional per-file hash requests") }
        for i in 0..<100 { XCTAssertEqual(try Data(contentsOf: batchDestination.appendingPathComponent("small-file-batch/file-\(i).bin")), Data(repeating: UInt8(i), count: 4096)) }
        let info = try await Task.detached { try client.info() }.value
        XCTAssertEqual(info.name, "Fixture Android"); XCTAssertEqual(info.storages.count, 2)
        let list = try await Task.detached { try client.entries("list", "/sdcard") }.value
        XCTAssertTrue(list.contains { $0.path == "/sdcard/friend's photos" })
        let destination = root.appendingPathComponent("downloads"); try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let result = try await Task.detached { try runner.run(pairing.executable, ["-s", pairing.identifier, "pull", "-a", "/sdcard/friend's photos", destination.path], output: { _ in }) }.value
        XCTAssertTrue(result.contains("MB/s"))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("friend's photos/nested/photo.jpg")), Data(repeating: 7, count: 128*1024))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("friend's photos/empty").path))
        do { _ = try await Task.detached { try runner.run(pairing.executable, ["pull", "-a", "/sdcard/friend's photos", destination.path]) }.value; XCTFail("Must protect existing folder") } catch {}
        let upload = root.appendingPathComponent("upload"); try FileManager.default.createDirectory(at: upload.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: upload.appendingPathComponent("hello.txt"))
        for i in 0..<140 { try Data(repeating: UInt8(i), count: i == 0 ? 0 : 4096).write(to: upload.appendingPathComponent("file-\(i).bin")) }
        let uploadConnectionsBefore = Int(try String(contentsOf: root.appendingPathComponent("connections.txt"))) ?? 0
        _ = try await Task.detached { try runner.run(pairing.executable, ["push", upload.path, "/sdcard/"]) }.value
        let uploadConnectionsAfter = Int(try String(contentsOf: root.appendingPathComponent("connections.txt"))) ?? 0
        if ProcessInfo.processInfo.environment["PHONEBRIDGE_BASELINE"] == nil {
            XCTAssertEqual(uploadConnectionsAfter - uploadConnectionsBefore, PeerRuntime.available ? 6 : 2, "Verified uploads add status, existence and checksum requests; each TLS connection is still reused up to 128 requests")
        }
        for i in 0..<140 { XCTAssertEqual(try Data(contentsOf: internalRoot.appendingPathComponent("upload/file-\(i).bin")), Data(repeating: UInt8(i), count: i == 0 ? 0 : 4096)) }
        XCTAssertEqual(try String(contentsOf: internalRoot.appendingPathComponent("upload/hello.txt")), "hello")
        let exists = try await Task.detached { try runner.run(pairing.executable, ["shell", "if [ -e '/sdcard/upload' ]; then echo EXISTS; else echo ABSENT; fi"]) }.value
        XCTAssertEqual(exists, "EXISTS")
        do { _ = try await Task.detached { try runner.run(pairing.executable, ["push", upload.path, "/sdcard/"]) }.value; XCTFail("Must protect existing upload") } catch {}
        do { _ = try await Task.detached { try client.request("list", path: "/sdcard/../../") }.value; XCTFail("Traversal allowed") } catch {}
        do { _ = try await Task.detached { try client.request("delete", path: "/sdcard", method: "POST") }.value; XCTFail("Root deletion allowed") } catch {}
        do { _ = try await Task.detached { try client.entries("list", "/sdcard/Android/data") }.value; XCTFail("Protected app folder allowed") } catch {}
        // A server idle timeout must reconnect transparently rather than break browsing.
        try await Task.sleep(nanoseconds: 3_300_000_000)
        let reconnectedInfo = try await Task.detached { try client.info() }.value
        XCTAssertEqual(reconnectedInfo.name, "Fixture Android")
        let wrong = WirelessClient(try WirelessPairing(link: pairing.executable.replacingOccurrences(of: pairing.fingerprint, with: self.pin)))
        defer { wrong.close() }
        do { _ = try await Task.detached { try wrong.info() }.value; XCTFail("Wrong TLS pin accepted") } catch {}
        let unauthorized = WirelessClient(try WirelessPairing(link: pairing.executable.replacingOccurrences(of: pairing.token, with: self.token)))
        defer { unauthorized.close() }
        do { _ = try await Task.detached { try unauthorized.info() }.value; XCTFail("Wrong token accepted") } catch {}
        _ = try await Task.detached { try runner.run(pairing.executable, ["shell", "rm -r -- '/sdcard/upload'"]) }.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: internalRoot.appendingPathComponent("upload").path))
        let card = root.appendingPathComponent("EED2-A2C1/card.txt")
        try Data("memory card".utf8).write(to: card)
        let cardPath = try XCTUnwrap(info.storages.last?.path) + "/card.txt"
        _ = try await Task.detached { try runner.run(pairing.executable, ["pull", "-a", cardPath, destination.path]) }.value
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("card.txt")), "memory card")
        let modelDestination = root.appendingPathComponent("model-downloads")
        try FileManager.default.createDirectory(at: modelDestination, withIntermediateDirectories: true)
        let model = await MainActor.run { () -> BridgeModel in
            let value = BridgeModel(); value.destination = modelDestination; value.pairWireless(pairing.executable); return value
        }
        for _ in 0..<500 { if await MainActor.run(body: { !model.busy }) { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let connected = await MainActor.run { model.serial == pairing.identifier && model.files.contains { $0.path == "/sdcard/friend's photos" } && model.errorMessage == nil }
        XCTAssertTrue(connected)
        await MainActor.run { model.download(entries: [PhoneFile(path: "/sdcard/friend's photos", isDirectory: true)], into: modelDestination) }
        for _ in 0..<500 { if await MainActor.run(body: { !model.busy }) { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let completed = await MainActor.run { model.transferComplete && model.progress == 1 && model.errorMessage == nil }
        XCTAssertTrue(completed)
        XCTAssertEqual(try Data(contentsOf: modelDestination.appendingPathComponent("friend's photos/nested/photo.jpg")), Data(repeating: 7, count: 128*1024))
        await MainActor.run { model.createFolder(named: "Restored photos 📷", phone: true, parent: "/sdcard", device: pairing.identifier) }
        for _ in 0..<500 { if await MainActor.run(body: { !model.busy }) { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let newFolderAppeared = await MainActor.run { model.files.contains { $0.path == "/sdcard/Restored photos 📷" && $0.isDirectory } && model.errorMessage == nil }
        XCTAssertTrue(newFolderAppeared)
        XCTAssertTrue(FileManager.default.fileExists(atPath: internalRoot.appendingPathComponent("Restored photos 📷").path))
        do { _ = try await Task.detached { try runner.run(pairing.executable, ["shell", "mkdir -- '/sdcard/Restored photos 📷'"]) }.value; XCTFail("Existing folder must be rejected") } catch {}
        let cardFolderPath = try XCTUnwrap(info.storages.last?.path) + "/New card folder"
        _ = try await Task.detached { try runner.run(pairing.executable, ["shell", "mkdir -- " + shellQuote(cardFolderPath)]) }.value
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("EED2-A2C1/New card folder").path))
        let large = internalRoot.appendingPathComponent("cancel.bin")
        try Data(repeating: 4, count: 64*1024*1024).write(to: large)
        do {
            _ = try await Task.detached { try runner.run(pairing.executable, ["pull", "-a", "/sdcard/cancel.bin", destination.path], output: { _ in runner.cancel() }) }.value
            XCTFail("Active transfer did not cancel")
        } catch { XCTAssertTrue(error.localizedDescription.lowercased().contains("cancel")) }
        if PeerRuntime.available {
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("cancel.bin").path), "Verified transfers keep partial files staged until checks pass")
        } else {
            XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("cancel.bin").path))
        }
        do { _ = try runner.run(pairing.executable, ["devices"]); XCTFail("Cancelled runner accepted work") } catch {}
    }
}
