import XCTest
@testable import Skiff

final class LocalCopyTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Skiff-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    func testCopiesHiddenFilesEmptyFoldersAndLeavesSourceIntact() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Photos")
        let target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("empty/nested"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data(repeating: 42, count: 2 * 1024 * 1024).write(to: source.appendingPathComponent(".hidden"))
        try Data().write(to: source.appendingPathComponent("zero"))
        let before = try TransferManifest.local(at: source)

        try LocalCopyService.copy(sources: [source], into: target)

        XCTAssertEqual(try TransferManifest.local(at: source), before)
        XCTAssertEqual(try TransferManifest.local(at: target.appendingPathComponent("Photos")), before)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: target.path).contains { $0.hasPrefix(".skiff-stage-") })
    }

    func testPreservesPermissionsDatesAndExtendedAttributes() throws {
        let root = try fixture()
        defer {
            _ = chmod(root.appendingPathComponent("target/Tools/locked").path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        let source = root.appendingPathComponent("Tools")
        let target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("locked"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let script = source.appendingPathComponent("run.sh")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: script)
        try Data("inside".utf8).write(to: source.appendingPathComponent("locked/file.txt"))
        XCTAssertEqual(chmod(script.path, 0o750), 0)
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: script.path)
        let note = Array("Finder comment".utf8)
        XCTAssertEqual(setxattr(script.path, "com.example.skiff-test", note, note.count, 0, 0), 0)
        let folderDate = Date(timeIntervalSince1970: 1_500_000_000)
        try FileManager.default.setAttributes([.modificationDate: folderDate, .posixPermissions: 0o555], ofItemAtPath: source.appendingPathComponent("locked").path)
        defer { _ = chmod(source.appendingPathComponent("locked").path, 0o755) }

        try LocalCopyService.copy(sources: [source], into: target)

        let copiedScript = target.appendingPathComponent("Tools/run.sh")
        let attributes = try FileManager.default.attributesOfItem(atPath: copiedScript.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o750, "Executable permission lost")
        XCTAssertEqual((attributes[.modificationDate] as? Date)?.timeIntervalSince1970, date.timeIntervalSince1970)
        var copiedNote = [UInt8](repeating: 0, count: 64)
        let length = getxattr(copiedScript.path, "com.example.skiff-test", &copiedNote, copiedNote.count, 0, 0)
        XCTAssertEqual(length, note.count, "Extended attribute lost")
        XCTAssertEqual(Array(copiedNote.prefix(max(0, length))), note)
        let folder = try FileManager.default.attributesOfItem(atPath: target.appendingPathComponent("Tools/locked").path)
        XCTAssertEqual((folder[.posixPermissions] as? NSNumber)?.intValue, 0o555, "Read-only folder permission lost")
        XCTAssertEqual((folder[.modificationDate] as? Date)?.timeIntervalSince1970, folderDate.timeIntervalSince1970)
    }

    func testExistingDestinationBlocksEntireBatchBeforeCopying() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        try Data("first".utf8).write(to: first)
        try Data("source".utf8).write(to: second)
        try Data("existing".utf8).write(to: target.appendingPathComponent("second"))

        XCTAssertThrowsError(try LocalCopyService.copy(sources: [first, second], into: target))

        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("second")), "existing")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("first").path))
    }

    func testRejectsCopyIntoSourceAndSymbolicLinks() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("nested"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try LocalCopyService.copy(sources: [source], into: source.appendingPathComponent("nested")))
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try LocalCopyService.copy(sources: [link], into: root))
    }

    func testCancellationRemovesStageWithoutPublishingOrChangingSource() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("large.bin"), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let bytes = Data(repeating: 5, count: 3 * 1024 * 1024)
        try bytes.write(to: source)
        XCTAssertThrowsError(try LocalCopyService.copy(sources: [source], into: target) { update in
            if update.phase == .copying && update.copiedBytes > 0 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    func testChangedSourceIsRejectedBeforePublication() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.bin"), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("original".utf8).write(to: source)
        XCTAssertThrowsError(try LocalCopyService.copy(sources: [source], into: target) { update in
            if update.phase == .verifying { try Data("modified".utf8).write(to: source) }
        })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        XCTAssertEqual(try String(contentsOf: source), "modified")
    }

    func testDestinationRaceNeverOverwritesExistingFile() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.bin"), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("source".utf8).write(to: source)
        XCTAssertThrowsError(try LocalCopyService.copy(sources: [source], into: target) { update in
            if update.phase == .verifying { try Data("racer".utf8).write(to: target.appendingPathComponent("source.bin")) }
        })
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("source.bin")), "racer")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["source.bin"])
    }

    func testCorruptStagedDataIsRejected() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.bin"), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("correct".utf8).write(to: source)
        XCTAssertThrowsError(try LocalCopyService.copy(sources: [source], into: target) { update in
            if update.phase == .verifying {
                let stages = try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)
                let stage = try XCTUnwrap(stages.first { $0.lastPathComponent.hasPrefix(".skiff-stage-") })
                try Data("corrupt".utf8).write(to: stage.appendingPathComponent("source.bin"))
            }
        })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        XCTAssertEqual(try String(contentsOf: source), "correct")
    }

    @MainActor
    func testTwoPaneModelCopiesBothDirectionsWithoutPhone() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let left = root.appendingPathComponent("laptop"), right = root.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: false)
        try Data("from laptop".utf8).write(to: left.appendingPathComponent("out.txt"))
        try Data("from drive".utf8).write(to: right.appendingPathComponent("back.txt"))
        let model = LocalCopyModel(leftFolder: left, rightFolder: right)
        model.leftSelection = [try XCTUnwrap(model.leftFiles.first { $0.name == "out.txt" }).path]
        model.copySelected(fromLeft: true)
        for _ in 0..<1000 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.busy); XCTAssertNil(model.errorMessage); XCTAssertTrue(model.transferComplete)
        XCTAssertEqual(try String(contentsOf: right.appendingPathComponent("out.txt")), "from laptop")
        model.rightSelection = [try XCTUnwrap(model.rightFiles.first { $0.name == "back.txt" }).path]
        model.copySelected(fromLeft: false)
        for _ in 0..<1000 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.busy); XCTAssertNil(model.errorMessage); XCTAssertTrue(model.transferComplete)
        XCTAssertEqual(model.progress, 1)
        XCTAssertEqual(try String(contentsOf: left.appendingPathComponent("back.txt")), "from drive")
        XCTAssertEqual(try String(contentsOf: right.appendingPathComponent("back.txt")), "from drive")
        XCTAssertEqual(try String(contentsOf: left.appendingPathComponent("out.txt")), "from laptop")
    }

    @MainActor
    func testModelCancelStopsCopyAndKeepsCapturedFolders() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let left = root.appendingPathComponent("laptop"), right = root.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: false)
        let source = left.appendingPathComponent("large.bin")
        try Data(repeating: 7, count: 8 * 1024 * 1024).write(to: source)
        let before = try TransferManifest.local(at: source)
        let model = LocalCopyModel(leftFolder: left, rightFolder: right)
        model.leftSelection = [try XCTUnwrap(model.leftFiles.first).path]
        model.copySelected(fromLeft: true)
        model.navigate(root, left: false)
        XCTAssertEqual(model.rightFolder, right)
        model.cancel()
        for _ in 0..<1000 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.busy); XCTAssertFalse(model.transferComplete)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.status.contains("cancelled"))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: right.path).isEmpty)
        XCTAssertEqual(try TransferManifest.local(at: source), before)
    }

    func testRealExternalDriveRoundTrip() throws {
        guard let path = ProcessInfo.processInfo.environment["SKIFF_LOCAL_TEST_VOLUME"] else {
            throw XCTSkip("Opt in with a disposable external-drive test location.")
        }
        let local = try fixture()
        let drive = URL(fileURLWithPath: path).appendingPathComponent(".skiff-local-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: local); try? FileManager.default.removeItem(at: drive) }
        let source = local.appendingPathComponent("Test photos with spaces")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("empty/nested"), withIntermediateDirectories: true)
        try Data(repeating: 0xA5, count: 32 * 1024 * 1024).write(to: source.appendingPathComponent(".hidden.bin"))
        try Data().write(to: source.appendingPathComponent("zero.txt"))
        let before = try TransferManifest.local(at: source)
        try LocalCopyService.copy(sources: [source], into: drive)
        let driveCopy = drive.appendingPathComponent(source.lastPathComponent)
        XCTAssertEqual(try TransferManifest.local(at: driveCopy), before)
        let returned = local.appendingPathComponent("returned")
        try FileManager.default.createDirectory(at: returned, withIntermediateDirectories: false)
        try LocalCopyService.copy(sources: [driveCopy], into: returned)
        XCTAssertEqual(try TransferManifest.local(at: returned.appendingPathComponent(source.lastPathComponent)), before)
        XCTAssertEqual(try TransferManifest.local(at: source), before)
        XCTAssertEqual(try TransferManifest.local(at: driveCopy), before)
    }

    func testStorageIdentityChangeAfterWritingStopsPublication() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.bin"), destination = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let bytes = Data(repeating: 9, count: 2 * 1024 * 1024)
        try bytes.write(to: source)
        let changed = StorageChangeFlag()
        XCTAssertThrowsError(try LocalCopyService.copy(sources: [source], into: destination, validateStorage: {
            if changed.value { throw BridgeError.message("fixture volume changed") }
        }, progress: { update in
            if update.phase == .copying, update.copiedBytes > 0 { changed.set() }
        })) { XCTAssertTrue($0.localizedDescription.contains("volume changed")) }
        XCTAssertTrue(changed.value)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }
}

private final class StorageChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return changed }
    func set() { lock.lock(); changed = true; lock.unlock() }
}
