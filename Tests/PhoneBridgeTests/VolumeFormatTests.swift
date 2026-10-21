import XCTest
@testable import PhoneBridge

final class VolumeFormatTests: XCTestCase {
    func testEligibleExternalVolumeNeedsTypedConfirmationAndValidatedLabel() async throws {
        let fake = FakeVolumeCommands()
        let service = VolumeFormatService(execute: { try await fake.run($0) })
        let available = try await service.eligibleVolumes()
        let volume = try XCTUnwrap(available.first)
        XCTAssertEqual(volume.deviceIdentifier, "disk9s1")
        XCTAssertThrowsError(try VolumeFormatRequest(volume: volume, filesystem: .exFAT, name: "PHONEBRIDGE", confirmation: "ERASE"))
        XCTAssertThrowsError(try VolumeFormatRequest(volume: volume, filesystem: .exFAT, name: "BAD;NAME", confirmation: "ERASE disk9s1"))
        XCTAssertThrowsError(try VolumeFormatRequest(volume: volume, filesystem: .exFAT, name: "-FORCE", confirmation: "ERASE disk9s1"))
        XCTAssertThrowsError(try VolumeFormatRequest(volume: volume, filesystem: .fat32, name: "NAME TOO LONG", confirmation: "ERASE disk9s1"))
        let calls = await fake.eraseCalls
        XCTAssertTrue(calls.isEmpty)
    }

    func testInternalSyntheticMissingIdentityAndSystemVolumesAreNotOffered() async throws {
        for mode in [FakeVolumeCommands.Mode.internalMedia, .synthetic, .missingUUID, .systemMount, .readOnly, .wholeDisk, .nonUSB, .mbr] {
            let fake = FakeVolumeCommands(mode: mode)
            let service = VolumeFormatService(execute: { try await fake.run($0) })
            let volumes = try await service.eligibleVolumes()
            XCTAssertTrue(volumes.isEmpty, "Unsafe fixture was offered: \(mode)")
            let calls = await fake.eraseCalls
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testOnlyConfirmedVolumeCommandIsIssuedAndResultIsChecked() async throws {
        for filesystem in [VolumeFilesystem.exFAT, .fat32] {
            let fake = FakeVolumeCommands()
            let service = VolumeFormatService(execute: { try await fake.run($0) })
            let available = try await service.eligibleVolumes()
            let request = try VolumeFormatRequest(volume: XCTUnwrap(available.first), filesystem: filesystem, name: "PHONEBRIDGE", confirmation: "ERASE disk9s1")
            try await service.format(request)
            let calls = await fake.eraseCalls
            XCTAssertEqual(calls, [["eraseVolume", filesystem.rawValue, "PHONEBRIDGE", "disk9s1"]])
            XCTAssertFalse(calls.flatMap { $0 }.contains("eraseDisk"))
            XCTAssertFalse(calls.flatMap { $0 }.contains("force"))
        }
    }

    func testDriveSwapAndUnmountAfterConfirmationNeverIssueErase() async throws {
        for mode in [FakeVolumeCommands.Mode.swapped, .lateSwap, .unmounted, .internalMedia] {
            let fake = FakeVolumeCommands()
            let service = VolumeFormatService(execute: { try await fake.run($0) })
            let available = try await service.eligibleVolumes()
            let request = try VolumeFormatRequest(volume: XCTUnwrap(available.first), filesystem: .exFAT, name: "PHONEBRIDGE", confirmation: "ERASE disk9s1")
            await fake.setMode(mode)
            do { try await service.format(request); XCTFail("Changed target must be rejected") }
            catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
            let calls = await fake.eraseCalls
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testCommandFailureIsReportedWithoutRetryOrEscalation() async throws {
        let fake = FakeVolumeCommands()
        let service = VolumeFormatService(execute: { try await fake.run($0) })
        let available = try await service.eligibleVolumes()
        let request = try VolumeFormatRequest(volume: XCTUnwrap(available.first), filesystem: .exFAT, name: "PHONEBRIDGE", confirmation: "ERASE disk9s1")
        await fake.setMode(.commandFailure)
        do { try await service.format(request); XCTFail("Failed format must not succeed") }
        catch { XCTAssertTrue(error.localizedDescription.contains("fixture denied")) }
        let calls = await fake.eraseCalls
        XCTAssertEqual(calls.count, 1)
    }

    func testUnexpectedFormatResultIsNotReportedAsSuccessOrRetried() async throws {
        let fake = FakeVolumeCommands()
        let service = VolumeFormatService(execute: { try await fake.run($0) })
        let available = try await service.eligibleVolumes()
        let request = try VolumeFormatRequest(volume: XCTUnwrap(available.first), filesystem: .exFAT, name: "PHONEBRIDGE", confirmation: "ERASE disk9s1")
        await fake.setMode(.postMismatch)
        do { try await service.format(request); XCTFail("An unexpected filesystem must fail verification") }
        catch { XCTAssertTrue(error.localizedDescription.contains("could not be verified")) }
        let calls = await fake.eraseCalls
        XCTAssertEqual(calls.count, 1)
    }

    @MainActor
    func testFormattingBlocksCopyActionsAcrossWorkspaces() async throws {
        let fake = FakeVolumeCommands(mode: .slow)
        let service = VolumeFormatService(execute: { try await fake.run($0) })
        let available = try await service.eligibleVolumes()
        let request = try VolumeFormatRequest(volume: XCTUnwrap(available.first), filesystem: .exFAT, name: "PHONEBRIDGE", confirmation: "ERASE disk9s1")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneBridge-format-state-\(UUID().uuidString)")
        let source = root.appendingPathComponent("source"), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: source.appendingPathComponent("keep.txt"))
        defer { try? FileManager.default.removeItem(at: root) }
        let formatter = VolumeFormatModel(service: service)
        let one = WorkspaceModel(local: LocalCopyModel(leftFolder: source, rightFolder: target), formatter: formatter, readUSB: { "" })
        let two = WorkspaceModel(local: LocalCopyModel(leftFolder: source, rightFolder: target), formatter: formatter, readUSB: { "" })
        one.left = .drive(WorkspaceVolume(root: URL(fileURLWithPath: request.volume.mountPoint), name: request.volume.name, uuid: request.volume.volumeUUID))
        one.local.leftSelection = [try XCTUnwrap(one.local.leftFiles.first).path]
        XCTAssertTrue(formatter.start(request))
        XCTAssertTrue(WorkspaceActivity.shared.formatting)
        XCTAssertFalse(one.canBrowse); XCTAssertFalse(two.canChangeStorage)
        two.local.leftSelection = [try XCTUnwrap(two.local.leftFiles.first).path]
        two.copy(fromLeft: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("keep.txt").path))
        for _ in 0..<1000 { if !formatter.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(formatter.busy); XCTAssertFalse(WorkspaceActivity.shared.formatting)
        XCTAssertNil(formatter.errorMessage)
        XCTAssertEqual(one.left, .unavailable(source.path), "Formatted storage must be explicitly reselected")
        XCTAssertTrue(one.local.leftSelection.isEmpty)
        XCTAssertTrue(one.local.leftFiles.isEmpty)
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("keep.txt")), "keep")
    }
}

private actor FakeVolumeCommands {
    enum Mode { case valid, internalMedia, synthetic, missingUUID, systemMount, readOnly, wholeDisk, nonUSB, swapped, lateSwap, unmounted, commandFailure, postMismatch, slow, mbr }
    private var mode: Mode
    private var formatted = false
    private var newName = "TEST USB"
    private var newType = "exfat"
    private var infoCount = 0
    private(set) var eraseCalls: [[String]] = []

    init(mode: Mode = .valid) { self.mode = mode }
    func setMode(_ mode: Mode) { self.mode = mode }

    func run(_ args: [String]) async throws -> Data {
        if args == ["list", "-plist", "external", "physical"] {
            return try plist(["WholeDisks": ["disk9"], "AllDisksAndPartitions": [["DeviceIdentifier": "disk9", "Partitions": [["DeviceIdentifier": "disk9s1"]]]]])
        }
        if args == ["info", "-plist", "disk9"] {
            return try plist([
                "DeviceIdentifier": "disk9", "DeviceNode": "/dev/disk9", "ParentWholeDisk": "disk9",
                "WholeDisk": true, "Internal": mode == .internalMedia,
                "BusProtocol": mode == .nonUSB ? "Apple Fabric" : "USB",
                "VirtualOrPhysical": mode == .synthetic ? "Virtual" : "Physical",
                "WritableMedia": mode != .readOnly, "TotalSize": 32_000_000_000,
                "Content": mode == .mbr ? "FDisk_partition_scheme" : "GUID_partition_scheme",
                "DeviceTreePath": "IODeviceTree:/test/usb/original", "MediaName": "Fixture USB"
            ])
        }
        if args == ["info", "-plist", "disk9s1"] {
            infoCount += 1
            var info: [String: Any] = [
                "DeviceIdentifier": "disk9s1", "DeviceNode": "/dev/disk9s1", "ParentWholeDisk": "disk9",
                "WholeDisk": mode == .wholeDisk, "Internal": mode == .internalMedia,
                "BusProtocol": "USB", "VirtualOrPhysical": "Physical", "WritableMedia": true,
                "WritableVolume": mode != .readOnly, "TotalSize": 31_000_000_000,
                "MountPoint": mode == .systemMount ? "/" : mode == .unmounted ? "" : "/Volumes/" + newName,
                "VolumeName": newName, "FilesystemType": newType,
                "VolumeUUID": mode == .swapped || (mode == .lateSwap && infoCount >= 3) ? "22222222-2222-2222-2222-222222222222" : formatted ? "33333333-3333-3333-3333-333333333333" : "11111111-1111-1111-1111-111111111111",
                "DiskUUID": "44444444-4444-4444-4444-444444444444", "Content": "Microsoft Basic Data"
            ]
            if mode == .missingUUID { info.removeValue(forKey: "VolumeUUID") }
            return try plist(info)
        }
        if args.first == "eraseVolume" {
            eraseCalls.append(args)
            if mode == .slow { try await Task.sleep(nanoseconds: 100_000_000) }
            if mode == .commandFailure { throw BridgeError.message("fixture denied") }
            guard args.count == 4, args[3] == "disk9s1" else { throw BridgeError.message("Unsafe fake command") }
            formatted = true; newName = args[2]
            newType = mode == .postMismatch ? "msdos" : args[1] == "ExFAT" ? "exfat" : "msdos"
            return Data("Fixture only - no actual disk was formatted".utf8)
        }
        throw BridgeError.message("Unexpected fake disk command: \(args)")
    }

    private func plist(_ value: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
    }
}
