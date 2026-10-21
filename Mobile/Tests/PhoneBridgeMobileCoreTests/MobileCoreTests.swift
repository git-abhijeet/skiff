import XCTest
import Darwin
@testable import PhoneBridgeMobileCore

final class MobileCoreTests: XCTestCase {
    private let token = String(repeating: "a", count: 64)
    private let pin = String(repeating: "b", count: 64)

    func testPairingRejectsPublicHostsDuplicateCredentialsAndMalformedLinks() throws {
        let valid = "phonebridge://pair?host=192.168.1.3&port=45678&token=\(token)&pin=\(pin)"
        XCTAssertEqual(try PeerInvitation(link: valid).port, 45678)
        for link in [
            valid.replacingOccurrences(of: "192.168.1.3", with: "8.8.8.8"),
            valid.replacingOccurrences(of: "192.168.1.3", with: "192.168.001.3"),
            valid + "&token=" + token,
            valid + "#extra",
            valid.replacingOccurrences(of: "port=45678", with: "port=443"),
            valid.replacingOccurrences(of: "token=" + token, with: "token=bad"),
            valid.replacingOccurrences(of: "phonebridge://pair", with: "https://pair")
        ] { XCTAssertThrowsError(try PeerInvitation(link: link)) }
    }

    func testPathsRejectTraversalControlCharactersAndHiddenProtocolState() throws {
        for value in ["/sdcard/../secret", "/sdcard/./file", "/sdcard//file", "/sdcard/a\\b", "/sdcard/bad\nname", "/sdcard/.phonebridge-transfer-secret"] {
            XCTAssertThrowsError(try PeerFiles.path(value))
        }
        try PeerFiles.path("/sdcard/Friend's photos/%file.jpg")
        XCTAssertNil(PeerProgress(phase: .preparing, copied: 0, total: 0).fraction)
        XCTAssertEqual(PeerProgress(phase: .copying, copied: 10, total: 10).fraction, 0.99)
        XCTAssertEqual(PeerProgress(phase: .complete, copied: 0, total: 0).fraction, 1)
    }

    #if os(macOS)
    func testPinnedTLSFileExchangeAndNoOverwrite() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let peer = try fixture.peer()
        defer { peer.close() }
        let info = try await peer.info()
        XCTAssertTrue(info.allowsUploads)
        let file = fixture.root.appendingPathComponent("photo with spaces.bin")
        let bytes = Data(repeating: 0xA5, count: 4 * 1024 * 1024)
        try bytes.write(to: file)
        try await peer.send(file: file, to: "/sdcard")
        let listed = try await peer.list("/sdcard")
        XCTAssertTrue(listed.contains { $0.name == file.lastPathComponent })
        let received = try await peer.receive(path: "/sdcard/" + file.lastPathComponent, into: fixture.downloads)
        XCTAssertEqual(try Data(contentsOf: received), bytes)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        do { try await peer.send(file: file, to: "/sdcard"); XCTFail("Existing upload was overwritten") }
        catch { XCTAssertEqual(try Data(contentsOf: fixture.shared.appendingPathComponent(file.lastPathComponent)), bytes) }
        do { _ = try await peer.receive(path: "/sdcard/" + file.lastPathComponent, into: fixture.downloads); XCTFail("Existing download was overwritten") }
        catch { XCTAssertEqual(try Data(contentsOf: received), bytes) }
    }

    func testUploadResumesPersistedAndroidProtocolPartialAndHandlesZeroBytes() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let peer = try fixture.peer()
        defer { peer.close() }
        let source = fixture.root.appendingPathComponent("resume.bin")
        let bytes = Data(repeating: 7, count: 4 * 1024 * 1024)
        try bytes.write(to: source)
        let digest = try PeerFiles.digest(source)
        let id = PeerFiles.key(peer.invitation.pin + "\n/sdcard/resume.bin\n" + digest)
        try bytes.prefix(1024 * 1024).write(to: fixture.shared.appendingPathComponent(".phonebridge-transfer-" + id + ".partial"))
        let metadata: [String: Any] = ["path": "/sdcard/resume.bin", "size": bytes.count, "sha256": digest]
        try JSONSerialization.data(withJSONObject: metadata).write(to: fixture.shared.appendingPathComponent(".phonebridge-transfer-" + id + ".json"))
        let meter = Meter()
        try await peer.send(file: source, to: "/sdcard") { meter.record($0) }
        XCTAssertEqual(meter.firstOffset, 1024 * 1024)
        XCTAssertEqual(try Data(contentsOf: fixture.shared.appendingPathComponent("resume.bin")), bytes)
        let zero = fixture.root.appendingPathComponent("zero.bin")
        try Data().write(to: zero)
        try await peer.send(file: zero, to: "/sdcard")
        let received = try await peer.receive(path: "/sdcard/zero.bin", into: fixture.downloads)
        XCTAssertEqual(try Data(contentsOf: received), Data())
    }

    func testWrongPinAndReadOnlyPermissionsAreEnforced() async throws {
        let fixture = try Fixture(readOnly: true)
        defer { fixture.close() }
        let wrong = try fixture.peer(link: fixture.link.replacingOccurrences(of: try PeerInvitation(link: fixture.link).pin, with: String(repeating: "0", count: 64)))
        do { _ = try await wrong.info(); XCTFail("Wrong certificate pin accepted") }
        catch { wrong.close() }
        let peer = try fixture.peer()
        defer { peer.close() }
        let info = try await peer.info()
        XCTAssertFalse(info.allowsUploads)
        let token = try PeerInvitation(link: fixture.link).token
        let unauthorized = try fixture.peer(link: fixture.link.replacingOccurrences(of: token, with: String(repeating: "f", count: 64)))
        defer { unauthorized.close() }
        do { _ = try await unauthorized.info(); XCTFail("Wrong bearer token accepted") }
        catch { XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.shared.appendingPathComponent("keep.txt").path)) }
        let source = fixture.root.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: source)
        do { try await peer.send(file: source, to: "/sdcard"); XCTFail("Read-only peer accepted an upload") }
        catch { XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.shared.appendingPathComponent("keep.txt").path)) }
        XCTAssertEqual(try String(contentsOf: source), "keep")
    }

    func testCancellationKeepsDownloadUnpublishedAndRetryResumes() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let peer = try fixture.peer()
        defer { peer.close() }
        let bytes = Data(repeating: 42, count: 16 * 1024 * 1024)
        try bytes.write(to: fixture.shared.appendingPathComponent("large.bin"))
        let cancellation = CancellationBox()
        let work = Task {
            _ = try await peer.receive(path: "/sdcard/large.bin", into: fixture.downloads) { update in
                if update.phase == .copying, update.copied >= 1024 * 1024 { cancellation.cancel() }
            }
        }
        cancellation.set(work)
        do { try await work.value; XCTFail("Cancellation succeeded unexpectedly") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("large.bin").path))
        let meter = Meter()
        let target = try await peer.receive(path: "/sdcard/large.bin", into: fixture.downloads) { meter.record($0) }
        XCTAssertGreaterThan(meter.firstOffset ?? 0, 0)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
    }

    func testCorruptRecoveryBytesAreDiscardedBeforePublication() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let peer = try fixture.peer()
        defer { peer.close() }
        let payload = Data(repeating: 31, count: 2 * 1024 * 1024)
        let source = fixture.shared.appendingPathComponent("corrupt.bin")
        try payload.write(to: source)
        let hash = try PeerFiles.digest(source)
        let target = fixture.downloads.appendingPathComponent("corrupt.bin")
        let id = PeerFiles.key(peer.invitation.pin + "\n/sdcard/corrupt.bin\n" + target.standardizedFileURL.path + "\n" + hash)
        let partial = fixture.downloads.appendingPathComponent(".phonebridge-mobile-" + id + ".partial")
        let recovery = fixture.root.appendingPathComponent("recovery")
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: false)
        try Data(repeating: 99, count: 1024).write(to: partial)
        let journal = recovery.appendingPathComponent(id + ".json")
        try JSONSerialization.data(withJSONObject: ["partial": partial.lastPathComponent, "sha256": hash]).write(to: journal)
        do { _ = try await peer.receive(path: "/sdcard/corrupt.bin", into: fixture.downloads); XCTFail("Corrupt recovery published") }
        catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        }
        let retried = try await peer.receive(path: "/sdcard/corrupt.bin", into: fixture.downloads)
        XCTAssertEqual(try Data(contentsOf: retried), payload)
    }

    func testDestinationRacePreservesUnrelatedFile() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let peer = try fixture.peer()
        defer { peer.close() }
        try Data("source".utf8).write(to: fixture.shared.appendingPathComponent("race.txt"))
        let target = fixture.downloads.appendingPathComponent("race.txt")
        do {
            _ = try await peer.receive(path: "/sdcard/race.txt", into: fixture.downloads) { update in
                if update.phase == .verifying { _ = FileManager.default.createFile(atPath: target.path, contents: Data("unrelated".utf8)) }
            }
            XCTFail("Destination race overwrote an unrelated file")
        } catch { XCTAssertEqual(try String(contentsOf: target), "unrelated") }
        XCTAssertEqual(try String(contentsOf: fixture.shared.appendingPathComponent("race.txt")), "source")
    }
    #endif
}

#if os(macOS)
private final class Fixture {
    let root: URL
    let shared: URL
    let downloads: URL
    let link: String
    private let process: Process
    private let input: Pipe

    init(readOnly: Bool = false) throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let java = project.appendingPathComponent("Desktop/build/runtime/bin/java")
        let jar = project.appendingPathComponent("Desktop/build/PhoneBridge-Peer.jar")
        guard FileManager.default.isExecutableFile(atPath: java.path), FileManager.default.fileExists(atPath: jar.path) else {
            throw XCTSkip("Build the desktop protocol fixture with the main verify.sh first.")
        }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneBridge-mobile-\(UUID().uuidString)")
        shared = root.appendingPathComponent("shared"); downloads = root.appendingPathComponent("downloads")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        process = Process(); input = Pipe()
        let outputURL = root.appendingPathComponent("fixture-ready.log")
        try Data().write(to: outputURL)
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }
        process.executableURL = java
        process.arguments = ["-jar", jar.path, "serve", shared.path, root.appendingPathComponent("identity").path, "test-loopback"] + (readOnly ? ["read"] : [])
        process.standardInput = input; process.standardOutput = output; process.standardError = output
        try process.run()
        do {
            let deadline = Date().addingTimeInterval(15)
            var data = Data()
            while Date() < deadline {
                data = try Data(contentsOf: outputURL)
                if data.contains(10) { break }
                guard process.isRunning else { throw PeerError.rejected("The shared TLS fixture stopped during startup.") }
                Thread.sleep(forTimeInterval: 0.02)
            }
            guard data.contains(10) else { throw PeerError.rejected("The shared TLS fixture did not start within 15 seconds.") }
            let value = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            link = try XCTUnwrap((value["links"] as? [String])?.first)
        } catch {
            Self.stop(process, input: input)
            try FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func peer(link: String? = nil) throws -> MobilePeer {
        MobilePeer(invitation: try PeerInvitation(link: link ?? self.link), recoveryDirectory: root.appendingPathComponent("recovery"))
    }

    func close() {
        Self.stop(process, input: input)
        do { try FileManager.default.removeItem(at: root) }
        catch { XCTFail("Fixture cleanup failed: \(error)") }
    }

    private static func stop(_ process: Process, input: Pipe) {
        try? input.fileHandleForWriting.close()
        func wait() {
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        }
        wait()
        if process.isRunning { process.terminate(); wait() }
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL); wait() }
        XCTAssertFalse(process.isRunning, "The disposable TLS fixture could not stop.")
    }
}

private final class Meter: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: Int64?
    var firstOffset: Int64? { lock.lock(); defer { lock.unlock() }; return offset }
    func record(_ update: PeerProgress) {
        lock.lock(); defer { lock.unlock() }
        if update.phase == .copying, offset == nil { offset = update.copied }
    }
}

private final class CancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var work: Task<Void, Error>?
    private var requested = false
    func set(_ work: Task<Void, Error>) {
        lock.lock(); self.work = work; let stopped = requested; lock.unlock()
        if stopped { work.cancel() }
    }
    func cancel() {
        lock.lock(); requested = true; let work = work; lock.unlock()
        work?.cancel()
    }
}
#endif
