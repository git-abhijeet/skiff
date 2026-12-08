#if os(macOS)
import XCTest
import Security
import Darwin
@testable import SkiffMobileCore

/// Runs the iPhone host on this Mac (loopback) and drives it with the iPhone client and,
/// when the desktop runtime is built, with the shared Java client used by Android, Mac and Windows.
final class MobileHostTests: XCTestCase {
    private var root: URL!
    private var keychain: SecKeychain?
    private var keychainScope: [String: Any] { keychain.map { [kSecUseKeychain as String: $0] } ?? [:] }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Skiff-host-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("shared"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("downloads"), withIntermediateDirectories: true)
        // A disposable keychain keeps tests away from the login keychain.
        let password = "skiff-test"
        var created: SecKeychain?
        let status = root.appendingPathComponent("test.keychain").path.withCString { path in
            SecKeychainCreate(path, UInt32(password.utf8.count), password, false, nil, &created)
        }
        guard status == errSecSuccess, let created else { throw XCTSkip("Disposable keychain unavailable: \(status)") }
        keychain = created
    }

    override func tearDownWithError() throws {
        if let keychain { SecKeychainDelete(keychain) }
        try? FileManager.default.removeItem(at: root)
    }

    private var shared: URL { root.appendingPathComponent("shared") }
    private var downloads: URL { root.appendingPathComponent("downloads") }

    private func host(_ permissions: MobileHost.Permissions = .init()) async throws -> MobileHost {
        let identity = try HostIdentity.loadOrCreate(keychain: keychainScope)
        return try await MobileHost.start(sharing: shared, identity: identity, name: "Test iPhone", permissions: permissions)
    }

    private func client(_ host: MobileHost, link: String? = nil) throws -> MobilePeer {
        MobilePeer(invitation: try PeerInvitation(link: link ?? host.invitation(host: "127.0.0.1")), recoveryDirectory: root.appendingPathComponent("recovery"))
    }

    func testIdentityIsStableAndCertificateParses() throws {
        let first = try HostIdentity.loadOrCreate(keychain: keychainScope)
        XCTAssertNotNil(SecCertificateCreateWithData(nil, first.certificate as CFData), "Certificate DER is invalid")
        let again = try HostIdentity.loadOrCreate(keychain: keychainScope)
        XCTAssertEqual(first.pin, again.pin, "The pin changed between launches; recovery would break")
        XCTAssertTrue(PeerInvitation.isDigest(first.pin))
    }

    func testIPhoneToIPhoneExchangeResumeAndNoOverwrite() async throws {
        let host = try await host()
        defer { host.stop() }
        let peer = try client(host)
        defer { peer.close() }
        let info = try await peer.info()
        XCTAssertEqual(info.platform, "ios"); XCTAssertTrue(info.allowsUploads)

        // Send: name with spaces, '+' and unicode; 3 MiB so it spans many TLS records.
        let name = "Trip + photos é.bin"
        let source = root.appendingPathComponent(name)
        let bytes = Data((0..<(3 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: source)
        try await peer.send(file: source, to: "/sdcard")
        XCTAssertEqual(try Data(contentsOf: shared.appendingPathComponent(name)), bytes)
        let listed = try await peer.list("/sdcard")
        XCTAssertEqual(listed.map(\.name), [name])

        // Receive it back and verify; the original stays.
        let received = try await peer.receive(path: "/sdcard/" + name, into: downloads)
        XCTAssertEqual(try Data(contentsOf: received), bytes)

        // Existing names are never overwritten in either direction.
        do { try await peer.send(file: source, to: "/sdcard"); XCTFail("Upload overwrote an existing file") } catch {}
        XCTAssertEqual(try Data(contentsOf: shared.appendingPathComponent(name)), bytes)

        // Resume: a persisted partial upload continues from its offset.
        let resume = root.appendingPathComponent("resume.bin")
        let payload = Data(repeating: 9, count: 2 * 1024 * 1024)
        try payload.write(to: resume)
        let digest = try PeerFiles.digest(resume)
        let id = PeerFiles.key(peer.invitation.pin + "\n/sdcard/resume.bin\n" + digest)
        try payload.prefix(512 * 1024).write(to: shared.appendingPathComponent(".skiff-transfer-" + id + ".partial"))
        try JSONSerialization.data(withJSONObject: ["path": "/sdcard/resume.bin", "size": payload.count, "sha256": digest])
            .write(to: shared.appendingPathComponent(".skiff-transfer-" + id + ".json"))
        let offsets = OffsetLog()
        try await peer.send(file: resume, to: "/sdcard") { offsets.record($0) }
        XCTAssertEqual(offsets.first, 512 * 1024, "Upload restarted instead of resuming")
        XCTAssertEqual(try Data(contentsOf: shared.appendingPathComponent("resume.bin")), payload)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: shared.path).filter { $0.hasPrefix(".skiff-") }
        XCTAssertEqual(leftovers, [], "Staging files were left behind")
        let visible = try await peer.list("/sdcard")
        XCTAssertFalse(visible.contains { $0.name.hasPrefix(".skiff-") })
    }

    func testCredentialsPermissionsAndPathConfinement() async throws {
        let host = try await host(.init(read: true, write: false, delete: false))
        defer { host.stop() }
        let link = host.invitation(host: "127.0.0.1")
        let wrongPin = try client(host, link: link.replacingOccurrences(of: host.pin, with: String(repeating: "0", count: 64)))
        do { _ = try await wrongPin.info(); XCTFail("Wrong certificate pin accepted") } catch {}
        wrongPin.close()
        let wrongToken = try client(host, link: link.replacingOccurrences(of: host.token, with: String(repeating: "f", count: 64)))
        do { _ = try await wrongToken.info(); XCTFail("Wrong token accepted") } catch {}
        wrongToken.close()
        let peer = try client(host)
        defer { peer.close() }
        let info = try await peer.info()
        XCTAssertFalse(info.allowsUploads)
        let source = root.appendingPathComponent("blocked.txt")
        try Data("no".utf8).write(to: source)
        do { try await peer.send(file: source, to: "/sdcard"); XCTFail("Read-only share accepted an upload") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.appendingPathComponent("blocked.txt").path))
        // Links out of the shared folder are refused.
        try "secret".write(to: root.appendingPathComponent("outside.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: shared.appendingPathComponent("escape"), withDestinationURL: root)
        do { _ = try await peer.list("/sdcard/escape"); XCTFail("Symbolic link was followed out of the share") } catch {}
        do { _ = try await peer.receive(path: "/sdcard/escape/outside.txt", into: downloads); XCTFail("File outside the share was served") } catch {}
        let rows = try await peer.list("/sdcard")
        XCTAssertFalse(rows.contains { $0.name == "escape" }, "Symbolic link was listed")
    }

    /// Android, Mac and Windows all use the shared Java client; it must work against an iPhone host.
    func testJavaClientFolderUploadAndDownload() async throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let java = project.appendingPathComponent("Desktop/build/runtime/bin/java"), jar = project.appendingPathComponent("Desktop/build/Skiff-Peer.jar")
        guard FileManager.default.isExecutableFile(atPath: java.path), FileManager.default.fileExists(atPath: jar.path) else {
            throw XCTSkip("Build the desktop runtime with the main verify.sh first.")
        }
        let host = try await host()
        defer { host.stop() }
        let link = host.invitation(host: "127.0.0.1")
        let folder = root.appendingPathComponent("Album")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_500_000).write(to: folder.appendingPathComponent("big.bin"))
        try Data("c".utf8).write(to: folder.appendingPathComponent("nested/c + d.txt"))
        try Data().write(to: folder.appendingPathComponent("zero"))

        func transfer(_ request: [String: Any]) throws {
            let process = Process(); process.executableURL = java
            process.arguments = ["-cp", jar.path, "local.personal.skiff.DesktopMain", "transfer"]
            process.environment = ["SKIFF_PEER_STATE": root.appendingPathComponent("java-state").path]
            let input = Pipe(), output = Pipe(); process.standardInput = input; process.standardOutput = output; process.standardError = output
            try process.run()
            input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: request)); try input.fileHandleForWriting.close()
            let log = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, String(decoding: log, as: UTF8.self))
        }
        try transfer(["link": link, "source": folder.path, "parent": "/sdcard", "upload": true])
        try transfer(["link": link, "source": "/sdcard/Album", "parent": downloads.path, "upload": false])
        for item in ["big.bin", "nested/c + d.txt", "zero"] {
            XCTAssertEqual(try Data(contentsOf: shared.appendingPathComponent("Album/" + item)), try Data(contentsOf: folder.appendingPathComponent(item)), item)
            XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent("Album/" + item)), try Data(contentsOf: folder.appendingPathComponent(item)), item)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.appendingPathComponent("Album/empty").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("Album/empty").path))
    }
}

private final class OffsetLog: @unchecked Sendable {
    private let lock = NSLock(); private var value: Int64?
    var first: Int64? { lock.lock(); defer { lock.unlock() }; return value }
    func record(_ update: PeerProgress) { lock.lock(); if update.phase == .copying, value == nil { value = update.copied }; lock.unlock() }
}
#endif
