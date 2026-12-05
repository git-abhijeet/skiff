import XCTest
@testable import Skiff

@MainActor
final class USBHardwareTests: XCTestCase {
    func testRealPhoneCancellationCleansStageAndPreservesSource() async throws {
        guard let executable = ProcessInfo.processInfo.environment["SKIFF_REAL_ADB"],
              let serial = ProcessInfo.processInfo.environment["SKIFF_REAL_SERIAL"] else {
            throw XCTSkip("Connect and explicitly select an authorized disposable USB test session.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Skiff-cancel-\(UUID().uuidString)")
        let remote = "/sdcard/Download/.skiff-cancel-\(UUID().uuidString).bin"
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let transfer = CommandRunner(), maintenance = CommandRunner(), cancellation = USBHardwareCancellation()
        defer {
            _ = try? maintenance.run(executable, ["-s", serial, "shell", "rm -f -- \(shellQuote(remote))"])
            try? FileManager.default.removeItem(at: root)
        }
        _ = try maintenance.run(executable, ["-s", serial, "shell", "head -c 67108864 /dev/urandom > \(shellQuote(remote))"])
        let before = try maintenance.run(executable, ["-s", serial, "shell", "sha256sum -- \(shellQuote(remote))"])
        let service = USBTransferService(serial: serial, execute: { arguments, report in
            try await Task.detached {
                if report {
                    return try transfer.run(executable, arguments, output: { chunk in
                        if cancellation.consume(chunk) { transfer.cancel() }
                    })
                }
                return try transfer.run(executable, arguments)
            }.value
        }, maintenanceExecute: { arguments in
            try await Task.detached { try maintenance.run(executable, arguments) }.value
        }, checkCancellation: {
            if cancellation.stopped { throw BridgeError.message("Transfer cancelled.") }
        })
        do { _ = try await service.download(remotePath: remote, into: root); XCTFail("Real USB cancellation did not interrupt copying") }
        catch { XCTAssertTrue(error.localizedDescription.lowercased().contains("cancel")) }
        XCTAssertTrue(cancellation.stopped)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        let after = try maintenance.run(executable, ["-s", serial, "shell", "sha256sum -- \(shellQuote(remote))"])
        XCTAssertEqual(before, after)
        print("Real USB cancellation: incomplete destination and staging removed; phone source SHA-256 unchanged.")
    }
    func testRealPhoneVerifiedFolderRoundTripAndConflictProtection() async throws {
        guard let executable = ProcessInfo.processInfo.environment["SKIFF_REAL_ADB"],
              let serial = ProcessInfo.processInfo.environment["SKIFF_REAL_SERIAL"] else {
            throw XCTSkip("Connect and explicitly select an authorized disposable USB test session.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Skiff-phone-\(UUID().uuidString)")
        let source = root.appendingPathComponent("Photos test \(UUID().uuidString)")
        let downloads = root.appendingPathComponent("downloads")
        let remote = "/sdcard/Download/" + source.lastPathComponent
        try FileManager.default.createDirectory(at: source.appendingPathComponent("empty/nested"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try Data(repeating: 0xA5, count: 8 * 1024 * 1024).write(to: source.appendingPathComponent(".hidden.bin"))
        try Data().write(to: source.appendingPathComponent("zero.txt"))
        let expected = try TransferManifest.local(at: source)
        let runner = CommandRunner(), cleanup = CommandRunner()
        defer {
            _ = try? cleanup.run(executable, ["-s", serial, "shell", "rm -rf -- \(shellQuote(remote))"])
            try? FileManager.default.removeItem(at: root)
        }
        let service = USBTransferService(serial: serial, execute: { arguments, report in
            try await Task.detached {
                if report { return try runner.run(executable, arguments, output: { _ in }) }
                return try runner.run(executable, arguments)
            }.value
        }, maintenanceExecute: { arguments in
            try await Task.detached { try cleanup.run(executable, arguments) }.value
        }, checkCancellation: {})
        _ = try await service.upload(localURL: source, into: "/sdcard/Download")
        _ = try await service.download(remotePath: remote, into: downloads)
        let received = downloads.appendingPathComponent(source.lastPathComponent)
        XCTAssertEqual(try TransferManifest.local(at: received), expected)
        XCTAssertEqual(try TransferManifest.local(at: source), expected)
        do { _ = try await service.upload(localURL: source, into: "/sdcard/Download"); XCTFail("Existing phone destination was accepted") }
        catch { XCTAssertTrue(error.localizedDescription.contains("already exists")) }
        do { _ = try await service.download(remotePath: remote, into: downloads); XCTFail("Existing Mac destination was accepted") }
        catch { XCTAssertTrue(error.localizedDescription.contains("already exists")) }
        XCTAssertEqual(try TransferManifest.local(at: received), expected)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: downloads.path).allSatisfy { !$0.hasPrefix(".skiff-stage-") })
        print("Real USB phone: verified folder round trip, hidden/zero-byte files, nested empty folders, no overwrite and source preservation passed.")
    }
}

private final class USBHardwareCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var parser = TransferProgressParser()
    private var cancelled = false
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func consume(_ chunk: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, let fraction = parser.consume(chunk), fraction > 0, fraction < 1 else { return false }
        cancelled = true
        return true
    }
}
