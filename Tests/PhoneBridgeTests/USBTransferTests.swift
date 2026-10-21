import XCTest
@testable import PhoneBridge

final class USBTransferTests: XCTestCase {
    func testManifestIncludesHiddenFilesEmptyFoldersAndDeterministicHashes() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data("hidden".utf8).write(to: root.appendingPathComponent(".hidden"))
        try Data("nested".utf8).write(to: root.appendingPathComponent("nested/file.txt"))

        let first = try TransferManifest.local(at: root)
        let second = try TransferManifest.local(at: root)

        XCTAssertEqual(first, second)
        XCTAssertEqual(first.entries.map(\.relativePath), ["", ".hidden", "empty", "nested", "nested/file.txt"])
        XCTAssertEqual(first.entries.filter { $0.kind == .file }.count, 2)
        XCTAssertTrue(first.entries.filter { $0.kind == .file }.allSatisfy { $0.sha256?.count == 64 })
    }

    func testManifestRejectsSymbolicLinksAndUnsupportedNames() throws {
        let root = temporaryDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file")
        let link = root.appendingPathComponent("link")
        try Data("data".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try TransferManifest.local(at: root)) {
            XCTAssertTrue($0.localizedDescription.contains("Symbolic links"))
        }

        try FileManager.default.removeItem(at: link)
        try Data().write(to: root.appendingPathComponent("bad\tname"))
        XCTAssertThrowsError(try TransferManifest.local(at: root)) {
            XCTAssertTrue($0.localizedDescription.contains("tabs or newlines"))
        }
    }

    func testRemoteManifestParserRoundTripsFoldersAndHashes() throws {
        let root = temporaryDirectory().appendingPathComponent("Phone photos")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try Data("photo".utf8).write(to: root.appendingPathComponent(".hidden.jpg"))

        let local = try TransferManifest.local(at: root)
        let output = local.entries.map { entry in
            let path = entry.relativePath.isEmpty ? root.lastPathComponent : root.lastPathComponent + "/" + entry.relativePath
            return entry.kind == .directory
                ? "D\t\(path)\0"
                : "F\t\(path)\t\(entry.size)\t\(entry.sha256!)\0"
        }.joined()
        let remote = try TransferManifest.parseRemote(output, rootName: root.lastPathComponent)

        XCTAssertEqual(remote, local)
    }

    @MainActor
    func testVerifiedDownloadPublishesFolderOnlyAfterMatchingManifest() async throws {
        let remote = temporaryDirectory().appendingPathComponent("Camera")
        let target = temporaryDirectory()
        try FileManager.default.createDirectory(at: remote.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: remote.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: target)
        }
        try Data("photo".utf8).write(to: remote.appendingPathComponent(".hidden.jpg"))
        let fake = FakeUSBTransport(mode: .download(remote))
        let service = makeService(fake)

        _ = try await service.download(remotePath: "/sdcard/Camera", into: target)

        let published = target.appendingPathComponent("Camera")
        XCTAssertEqual(try TransferManifest.local(at: published), try TransferManifest.local(at: remote))
        XCTAssertFalse(try directoryNames(target).contains { $0.hasPrefix(".phonebridge-stage-") })
    }

    @MainActor
    func testCorruptDownloadIsNotPublishedAndStageIsRemoved() async throws {
        let remote = temporaryFile(name: "photo.jpg", contents: "correct")
        let target = temporaryDirectory()
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: remote.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: target)
        }
        let fake = FakeUSBTransport(mode: .download(remote))
        fake.corruptCopy = true

        do {
            _ = try await makeService(fake).download(remotePath: "/sdcard/photo.jpg", into: target)
            XCTFail("A corrupt staged copy must fail.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("verification failed"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("photo.jpg").path))
        XCTAssertFalse(try directoryNames(target).contains { $0.hasPrefix(".phonebridge-stage-") })
    }

    @MainActor
    func testDownloadDestinationRacePreservesExistingFileAndCleansStage() async throws {
        let remote = temporaryFile(name: "photo.jpg", contents: "source")
        let target = temporaryDirectory()
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: remote.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: target)
        }
        let fake = FakeUSBTransport(mode: .download(remote))
        fake.createDestinationRace = true

        await XCTAssertThrowsErrorAsync {
            _ = try await self.makeService(fake).download(remotePath: "/sdcard/photo.jpg", into: target)
        }
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("photo.jpg")), "racer")
        XCTAssertFalse(try directoryNames(target).contains { $0.hasPrefix(".phonebridge-stage-") })
    }

    @MainActor
    func testCancelledDownloadRemovesOwnedStageWithoutPublishing() async throws {
        let remote = temporaryFile(name: "photo.jpg", contents: "source")
        let target = temporaryDirectory()
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: remote.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: target)
        }
        let fake = FakeUSBTransport(mode: .download(remote))
        fake.cancelAfterCopy = true

        await XCTAssertThrowsErrorAsync {
            _ = try await self.makeService(fake).download(remotePath: "/sdcard/photo.jpg", into: target)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("photo.jpg").path))
        XCTAssertFalse(try directoryNames(target).contains { $0.hasPrefix(".phonebridge-stage-") })
    }

    @MainActor
    func testVerifiedUploadPublishesAndSourceMutationDoesNot() async throws {
        let source = temporaryFile(name: "upload.bin", contents: "upload")
        let remoteRoot = temporaryDirectory()
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: source.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: remoteRoot)
        }

        let successful = FakeUSBTransport(mode: .upload(remoteRoot))
        _ = try await makeService(successful).upload(localURL: source, into: "/sdcard/Download")
        XCTAssertEqual(try String(contentsOf: remoteRoot.appendingPathComponent("upload.bin")), "upload")
        XCTAssertFalse(try directoryNames(remoteRoot).contains { $0.hasPrefix(".phonebridge-stage-") })

        try FileManager.default.removeItem(at: remoteRoot.appendingPathComponent("upload.bin"))
        try Data("original".utf8).write(to: source)
        let mutated = FakeUSBTransport(mode: .upload(remoteRoot))
        mutated.mutateSourceAfterCopy = true
        await XCTAssertThrowsErrorAsync {
            _ = try await self.makeService(mutated).upload(localURL: source, into: "/sdcard/Download")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: remoteRoot.appendingPathComponent("upload.bin").path))
        XCTAssertFalse(try directoryNames(remoteRoot).contains { $0.hasPrefix(".phonebridge-stage-") })
    }

    @MainActor
    func testDiskFullDuringDownloadCleansPartialStage() async throws {
        try await assertTransferFailure(upload: false, fault: .diskFull)
    }

    @MainActor
    func testDiskFullDuringUploadCleansPartialStage() async throws {
        try await assertTransferFailure(upload: true, fault: .diskFull)
    }

    @MainActor
    func testDisconnectDuringDownloadCleansPartialStage() async throws {
        try await assertTransferFailure(upload: false, fault: .disconnected)
    }

    @MainActor
    func testDisconnectDuringUploadCleansPartialStage() async throws {
        try await assertTransferFailure(upload: true, fault: .disconnected)
    }

    @MainActor
    func testDisconnectedUploadReportsFailedRemoteCleanup() async throws {
        try await assertTransferFailure(upload: true, fault: .disconnected, cleanupFails: true)
    }

    @MainActor
    private func assertTransferFailure(upload: Bool, fault: FakeUSBTransport.Fault, cleanupFails: Bool = false) async throws {
        let source = temporaryFile(name: "failure.bin", contents: "unchanged source payload")
        let destination = temporaryDirectory()
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: source.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: destination)
        }
        let before = try Data(contentsOf: source)
        let fake = FakeUSBTransport(mode: upload ? .upload(destination) : .download(source))
        fake.fault = fault
        fake.cleanupFails = cleanupFails
        do {
            if upload {
                _ = try await makeService(fake).upload(localURL: source, into: "/sdcard/Download")
            } else {
                _ = try await makeService(fake).download(remotePath: "/sdcard/failure.bin", into: destination)
            }
            XCTFail("A partial transfer failure must not succeed.")
        } catch {
            if cleanupFails {
                XCTAssertTrue(error.localizedDescription.contains("Cleanup also failed"))
            } else if fault == .diskFull {
                XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
                XCTAssertEqual((error as NSError).code, Int(ENOSPC))
            } else {
                XCTAssertTrue(error.localizedDescription.contains("device disconnected"))
            }
        }
        XCTAssertTrue(fake.wrotePartial, "Fault must occur after a real partial staged write.")
        XCTAssertEqual(try Data(contentsOf: source), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("failure.bin").path))
        let stages = try directoryNames(destination).filter { $0.hasPrefix(".phonebridge-stage-") }
        XCTAssertEqual(stages.isEmpty, !cleanupFails)
    }

    @MainActor
    private func makeService(_ fake: FakeUSBTransport) -> USBTransferService {
        USBTransferService(
            serial: "FAKE",
            execute: { arguments, report in try await fake.execute(arguments, reportProgress: report) },
            maintenanceExecute: { arguments in try await fake.maintenance(arguments) },
            checkCancellation: {
                if fake.cancelled { throw BridgeError.message("Transfer cancelled.") }
            }
        )
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("PhoneBridge-\(UUID().uuidString)", isDirectory: true)
    }

    private func temporaryFile(name: String, contents: String) -> URL {
        let folder = temporaryDirectory()
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try! Data(contents.utf8).write(to: file)
        return file
    }

    private func directoryNames(_ directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
    }
}

@MainActor
private final class FakeUSBTransport {
    enum Fault {
        case diskFull
        case disconnected
    }

    enum Mode {
        case download(URL)
        case upload(URL)
    }

    let mode: Mode
    var corruptCopy = false
    var createDestinationRace = false
    var cancelAfterCopy = false
    var mutateSourceAfterCopy = false
    var cancelled = false
    var fault: Fault?
    var wrotePartial = false
    var cleanupFails = false
    private var stagedItem: URL?
    private var publishedItem: URL?

    init(mode: Mode) {
        self.mode = mode
    }

    func execute(_ arguments: [String], reportProgress: Bool) async throws -> String {
        guard arguments.count >= 4, arguments[0] == "-s" else {
            throw BridgeError.message("Unexpected fake ADB arguments.")
        }
        switch arguments[2] {
        case "pull":
            guard case .download(let source) = mode, arguments.count == 6 else {
                throw BridgeError.message("Unexpected fake pull.")
            }
            let stage = URL(fileURLWithPath: arguments[5]).appendingPathComponent(source.lastPathComponent)
            stagedItem = stage
            try injectFailure(at: stage)
            try FileManager.default.copyItem(at: source, to: stage)
            stagedItem = stage
            if corruptCopy {
                if (try stage.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
                    try Data("corrupt".utf8).write(to: stage.appendingPathComponent(".corrupt"))
                } else {
                    try Data("corrupt".utf8).write(to: stage)
                }
            }
            if createDestinationRace {
                try Data("racer".utf8).write(to: URL(fileURLWithPath: arguments[5]).deletingLastPathComponent().appendingPathComponent(source.lastPathComponent))
            }
            if cancelAfterCopy { cancelled = true }
            return "1 file pulled. 10.0 MB/s"
        case "push":
            guard case .upload(let remoteRoot) = mode, arguments.count == 5 else {
                throw BridgeError.message("Unexpected fake push.")
            }
            let source = URL(fileURLWithPath: arguments[3])
            let stage = remoteRoot.appendingPathComponent(".phonebridge-stage-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            let item = stage.appendingPathComponent(source.lastPathComponent)
            stagedItem = item
            try injectFailure(at: item)
            try FileManager.default.copyItem(at: source, to: item)
            stagedItem = item
            if mutateSourceAfterCopy { try Data("changed".utf8).write(to: source) }
            return "1 file pushed. 10.0 MB/s"
        case "shell":
            let script = arguments[3]
            if script.contains("find \"$base\" -print0") {
                switch mode {
                case .download(let source):
                    return try encodedManifest(source)
                case .upload:
                    guard let item = publishedItem ?? stagedItem else {
                        throw BridgeError.message("No fake remote item is available.")
                    }
                    return try encodedManifest(item)
                }
            }
            if script.contains("mv -n -- \"$stage\" \"$final\"") {
                guard case .upload(let remoteRoot) = mode, let stagedItem else {
                    throw BridgeError.message("No fake staged upload is available.")
                }
                let destination = remoteRoot.appendingPathComponent(stagedItem.lastPathComponent)
                guard !FileManager.default.fileExists(atPath: destination.path) else {
                    throw BridgeError.message("The destination appeared before publication; nothing was overwritten.")
                }
                try FileManager.default.moveItem(at: stagedItem, to: destination)
                try? FileManager.default.removeItem(at: stagedItem.deletingLastPathComponent())
                self.stagedItem = nil
                publishedItem = destination
            }
            return ""
        default:
            throw BridgeError.message("Unexpected fake ADB operation.")
        }
    }

    func maintenance(_ arguments: [String]) async throws -> String {
        if cleanupFails { throw BridgeError.message("device disconnected during cleanup") }
        if let stagedItem {
            try? FileManager.default.removeItem(at: stagedItem.deletingLastPathComponent())
            self.stagedItem = nil
        }
        return ""
    }

    private func injectFailure(at target: URL) throws {
        guard let fault else { return }
        try Data("partial".utf8).write(to: target)
        wrotePartial = true
        switch fault {
        case .diskFull:
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        case .disconnected:
            throw BridgeError.message("device disconnected during transfer")
        }
    }

    private func encodedManifest(_ url: URL) throws -> String {
        let manifest = try TransferManifest.local(at: url)
        let root = url.lastPathComponent
        return manifest.entries.map { entry in
            let path = entry.relativePath.isEmpty ? root : root + "/" + entry.relativePath
            switch entry.kind {
            case .directory:
                return "D\t\(path)\0"
            case .file:
                return "F\t\(path)\t\(entry.size)\t\(entry.sha256!)\0"
            }
        }.joined()
    }
}

private func XCTAssertThrowsErrorAsync(
    _ expression: () async throws -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await expression()
        XCTFail("Expected an error.", file: file, line: line)
    } catch {}
}
