import XCTest
@testable import PhoneBridge

final class WorkspaceTests: XCTestCase {
    @MainActor
    func testLocalCopiesAndSwapKeepSourcesAndPanePreferences() async throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let model = context.model
        model.local.leftGrid = true; model.local.rightGrid = false
        model.local.leftSelection = [try XCTUnwrap(model.local.leftFiles.first { $0.name == "laptop.txt" }).path]
        XCTAssertTrue(model.canCopy(fromLeft: true))
        model.copy(fromLeft: true)
        try await wait(model)
        XCTAssertEqual(try String(contentsOf: context.right.appendingPathComponent("laptop.txt")), "laptop payload")
        XCTAssertEqual(try String(contentsOf: context.left.appendingPathComponent("laptop.txt")), "laptop payload")
        model.swapSides()
        XCTAssertEqual(model.local.leftFolder, context.right)
        XCTAssertEqual(model.local.rightFolder, context.left)
        XCTAssertTrue(model.local.leftSelection.isEmpty); XCTAssertTrue(model.local.rightSelection.isEmpty)
        XCTAssertTrue(model.local.leftGrid); XCTAssertFalse(model.local.rightGrid)
        model.local.leftSelection = [try XCTUnwrap(model.local.leftFiles.first { $0.name == "drive.txt" }).path]
        model.copy(fromLeft: true)
        try await wait(model)
        XCTAssertEqual(try String(contentsOf: context.left.appendingPathComponent("drive.txt")), "drive payload")
        XCTAssertEqual(try String(contentsOf: context.right.appendingPathComponent("drive.txt")), "drive payload")
    }

    @MainActor
    func testDiscoveryDoesNotReplaceSelectedPhoneOrDestination() async throws {
        let context = try WorkspaceFixture(usbOutput: "List of devices attached\nNEW device model:New_Phone\n")
        defer { context.close() }
        let model = context.model
        model.phone.serial = "OLD"
        let original = WorkspaceEndpoint.phone(WorkspacePhone(id: "OLD", name: "Original", network: false))
        model.right = original
        model.phone.remotePath = "/sdcard/Download"
        await model.refreshDevices()
        XCTAssertEqual(model.right, original)
        XCTAssertEqual(model.phone.serial, "OLD")
        XCTAssertEqual(model.phone.remotePath, "/sdcard/Download")
        XCTAssertEqual(model.local.leftFolder, context.left)
        XCTAssertEqual(model.usbPhones.map(\.id), ["NEW"])
        XCTAssertFalse(model.available(model.right, left: false))
        XCTAssertFalse(model.canCopy(fromLeft: false))
    }

    @MainActor
    func testPhoneToLocalWorksWithPhoneOnEitherSide() async throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let previous = ProcessInfo.processInfo.environment["PHONEBRIDGE_ADB"]
        setenv("PHONEBRIDGE_ADB", context.adb.path, 1)
        defer { restore(previous) }
        let model = context.model
        configurePhone(model, left: false)
        model.phone.selection = ["/sdcard/phone.txt"]
        model.copy(fromLeft: false)
        try await wait(model)
        XCTAssertEqual(try String(contentsOf: context.left.appendingPathComponent("phone.txt")), "phone payload")
        model.swapSides()
        let target = context.root.appendingPathComponent("another destination")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        model.navigateLocal(target, left: false)
        model.phone.selection = ["/sdcard/phone.txt"]
        XCTAssertTrue(model.canCopy(fromLeft: true))
        model.copy(fromLeft: true)
        try await wait(model)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("phone.txt")), "phone payload")
        XCTAssertEqual(try String(contentsOf: context.phonePayload), "phone payload")
    }

    @MainActor
    func testLocalToPhoneUsesDisplayedRemoteFolderWithPhoneOnEitherSide() async throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let previous = ProcessInfo.processInfo.environment["PHONEBRIDGE_ADB"]
        setenv("PHONEBRIDGE_ADB", context.adb.path, 1)
        defer { restore(previous) }
        let model = context.model
        configurePhone(model, left: false)
        model.phone.remotePath = "/sdcard/Download"
        model.local.leftSelection = [try XCTUnwrap(model.local.leftFiles.first { $0.name == "laptop.txt" }).path]
        model.copy(fromLeft: true)
        try await wait(model)
        model.swapSides()
        model.local.rightSelection = [try XCTUnwrap(model.local.rightFiles.first { $0.name == "laptop.txt" }).path]
        model.copy(fromLeft: false)
        try await wait(model)
        let destinations = try String(contentsOf: context.pushLog).split(separator: "\n").map(String.init)
        XCTAssertEqual(destinations, ["/sdcard/Download/", "/sdcard/Download/"])
        XCTAssertEqual(try String(contentsOf: context.left.appendingPathComponent("laptop.txt")), "laptop payload")
    }

    @MainActor
    func testChangedMountBlocksQueuedPhoneJobAndFormatting() throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let model = context.model
        model.phone.serial = "TEST123"
        let invalid = MountBinding(root: context.right, uuid: "not-the-real-volume")
        let job = TransferJob(device: "TEST123", operation: .download([PhoneFile(path: "/sdcard/phone.txt", isDirectory: false)], context.right), localMount: invalid)
        model.phone.queuedJobs = [job]
        model.phone.queuePaused = true
        model.phone.resumeQueue()
        XCTAssertFalse(model.phone.busy)
        XCTAssertTrue(model.phone.queuePaused)
        XCTAssertEqual(model.phone.queuedJobs.count, 1)
        XCTAssertFalse(model.canChangeStorage)
        let volume = FormatVolume(deviceIdentifier: "disk9s1", parentIdentifier: "disk9", volumeUUID: "fixture", partitionUUID: UUID().uuidString,
                                  deviceTreePath: "fixture", parentSize: 32_000_000, size: 31_000_000, name: "TEST", mountPoint: "/Volumes/TEST", filesystem: "exfat")
        let request = try VolumeFormatRequest(volume: volume, filesystem: .exFAT, name: "PHONEBRIDGE", confirmation: "ERASE disk9s1")
        XCTAssertFalse(model.formatter.start(request))
        XCTAssertFalse(WorkspaceActivity.shared.formatting)
        XCTAssertFalse(FileManager.default.fileExists(atPath: context.right.appendingPathComponent("phone.txt").path))
        model.phone.clearQueue()
    }

    @MainActor
    func testExplicitUSBSelectionNeverSubstitutesAnotherDevice() async throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let previous = ProcessInfo.processInfo.environment["PHONEBRIDGE_ADB"]
        setenv("PHONEBRIDGE_ADB", context.adb.path, 1)
        defer { restore(previous) }
        context.model.phone.selectUSBDevice("MISSING")
        try await wait(context.model)
        XCTAssertEqual(context.model.phone.serial, "")
        XCTAssertTrue(context.model.phone.status.contains("No other phone"))
        XCTAssertTrue(context.model.phone.files.isEmpty)
    }

    @MainActor
    func testDragAcrossCopiesIntoDisplayedChildFolderAndKeepsSources() async throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let childURL = context.right.appendingPathComponent("dropped folder")
        try FileManager.default.createDirectory(at: childURL, withIntermediateDirectories: false)
        context.model.local.refresh(left: false)
        let child = try XCTUnwrap(context.model.local.rightFiles.first { $0.name == "dropped folder" })
        let file = try XCTUnwrap(context.model.local.leftFiles.first { $0.name == "laptop.txt" })
        let provider = context.model.dragProvider(file, left: true)
        XCTAssertTrue(context.model.acceptDrop([provider], left: false, into: child))
        for _ in 0..<1500 {
            if FileManager.default.fileExists(atPath: childURL.appendingPathComponent("laptop.txt").path), !context.model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(try String(contentsOf: childURL.appendingPathComponent("laptop.txt")), "laptop payload")
        XCTAssertEqual(try String(contentsOf: context.left.appendingPathComponent("laptop.txt")), "laptop payload")
        XCTAssertFalse(FileManager.default.fileExists(atPath: context.right.appendingPathComponent("laptop.txt").path))
    }

    @MainActor
    func testFinderStyleDropCopiesWithoutChangingDisplayedFolder() async throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let source = context.root.appendingPathComponent("Finder file.txt")
        try Data("finder payload".utf8).write(to: source)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: "public.file-url", visibility: .all) { completion in
            completion(source.dataRepresentation, nil); return nil
        }
        XCTAssertTrue(context.model.acceptDrop([provider], left: false))
        for _ in 0..<1500 {
            if FileManager.default.fileExists(atPath: context.right.appendingPathComponent(source.lastPathComponent).path), !context.model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(try String(contentsOf: context.right.appendingPathComponent(source.lastPathComponent)), "finder payload")
        XCTAssertEqual(try String(contentsOf: source), "finder payload")
        XCTAssertEqual(context.model.local.rightFolder, context.right)
    }

    func testUSBDiscoveryParsesOnlyAuthorizedDevices() {
        let result = USBDeviceDiscovery.parse("List of devices attached\nONE unauthorized\nTWO offline\nTHREE device model:Galaxy_Test transport_id:2\n")
        XCTAssertTrue(result.unauthorized)
        XCTAssertEqual(result.phones.map(\.id), ["THREE"])
        XCTAssertEqual(result.phones.first?.name, "Galaxy Test")
    }

    @MainActor
    func testInvalidNetworkPairingDoesNotAttachAnOlderSession() async throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        context.model.phone.connectionMode = "Network"
        context.model.phone.serial = "wireless:192.168.1.2:45678"
        await context.model.pairNetwork("not-a-pairing-link", left: true)
        XCTAssertEqual(context.model.left, .mac)
        XCTAssertEqual(context.model.right, .mac)
        XCTAssertNotNil(context.model.errorMessage)
    }

    @MainActor
    func testUseUSBWithMultiplePhonesDoesNotGuess() async throws {
        let context = try WorkspaceFixture(usbOutput: "List of devices attached\nONE device model:One\nTWO device model:Two\n")
        defer { context.close() }
        await context.model.useUSB()
        XCTAssertEqual(context.model.left, .mac)
        XCTAssertEqual(context.model.right, .mac)
        XCTAssertEqual(context.model.phone.serial, "")
        XCTAssertTrue(context.model.errorMessage?.contains("none was guessed") == true)
    }

    @MainActor
    func testFailedPhoneListingNeverReusesPreviousPhonesFiles() async throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let script = """
        #!/bin/sh
        if [ "$1" = devices ]; then printf 'List of devices attached\\nTEST123 device model:Fixture_Phone\\n'; exit 0; fi
        if [ "$3" = shell ]; then case "$4" in sm*) exit 0;; esac; fi
        echo 'Permission denied' >&2
        exit 1
        """
        try script.write(to: context.adb, atomically: true, encoding: .utf8)
        let previous = ProcessInfo.processInfo.environment["PHONEBRIDGE_ADB"]
        setenv("PHONEBRIDGE_ADB", context.adb.path, 1)
        defer { restore(previous) }
        context.model.phone.serial = "OLD"
        context.model.phone.files = [PhoneFile(path: "/sdcard/old-user-file.jpg", isDirectory: false)]
        let original = WorkspaceEndpoint.phone(WorkspacePhone(id: "OLD", name: "Old phone", network: false))
        context.model.right = original
        await context.model.choosePhone(Phone(id: "TEST123", name: "New phone"), left: false)
        XCTAssertEqual(context.model.right, original)
        XCTAssertTrue(context.model.phone.files.isEmpty)
        XCTAssertFalse(context.model.available(original, left: false))
        XCTAssertNotNil(context.model.errorMessage)
    }

    @MainActor
    func testClosingWorkspaceDoesNotHideStillRunningCopyFromFormatGuard() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneBridge-workspace-lifetime-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalCopyModel(leftFolder: root, rightFolder: root)
        var workspace: WorkspaceModel? = WorkspaceModel(local: local, readUSB: { "" })
        weak var weakWorkspace = workspace
        local.busy = true
        workspace = nil
        XCTAssertNil(weakWorkspace)
        XCTAssertTrue(WorkspaceActivity.shared.hasTransfersOrSharing)
        local.busy = false
        XCTAssertFalse(WorkspaceActivity.shared.hasTransfersOrSharing)
    }

    @MainActor
    func testPhoneListingCannotInjectPathsOutsideDisplayedFolder() async throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let script = """
        #!/bin/sh
        if [ "$1" = devices ]; then printf 'List of devices attached\\nTEST123 device model:Fixture_Phone\\n'; exit 0; fi
        if [ "$3" = shell ]; then
          case "$4" in sm*) exit 0;; esac
          printf 'F\\t/data/local/tmp/private.txt\\nF\\t/sdcard/../private.txt\\nF\\t/sdcard/good.txt\\nF\\t/sdcard/good.txt\\n'
          exit 0
        fi
        exit 1
        """
        try script.write(to: context.adb, atomically: true, encoding: .utf8)
        let previous = ProcessInfo.processInfo.environment["PHONEBRIDGE_ADB"]
        setenv("PHONEBRIDGE_ADB", context.adb.path, 1)
        defer { restore(previous) }
        await context.model.choosePhone(Phone(id: "TEST123", name: "Fixture phone"), left: false)
        XCTAssertEqual(context.model.phone.files.map(\.path), ["/sdcard/good.txt"])
    }

    @MainActor
    func testRemoteGridUsesListSelectionAsRangeAnchorAfterSwitch() throws {
        let context = try WorkspaceFixture()
        defer { context.close() }
        let model = context.model
        configurePhone(model, left: false)
        let files = ["a", "b", "c", "d"].map { PhoneFile(path: "/sdcard/" + $0, isDirectory: false) }
        model.phone.files = files
        model.local.rightGrid = true
        model.selectRemote(files[0])
        model.local.rightGrid = false
        model.phone.selection = [files[2].path]
        model.local.rightGrid = true
        model.selectRemote(files[3], extending: true)
        XCTAssertEqual(model.phone.selection, Set(files[2...3].map(\.path)))
    }

    @MainActor
    private func configurePhone(_ model: WorkspaceModel, left: Bool) {
        model.phone.serial = "TEST123"
        model.usbPhones = [Phone(id: "TEST123", name: "Fixture phone")]
        model.phone.files = [PhoneFile(path: "/sdcard/phone.txt", isDirectory: false)]
        model.setEndpoint(.phone(WorkspacePhone(id: "TEST123", name: "Fixture phone", network: false)), left: left)
    }

    @MainActor
    private func wait(_ model: WorkspaceModel) async throws {
        for _ in 0..<1500 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.errorMessage)
    }

    private func restore(_ previous: String?) { if let previous { setenv("PHONEBRIDGE_ADB", previous, 1) } else { unsetenv("PHONEBRIDGE_ADB") } }
}

@MainActor
private final class WorkspaceFixture {
    let root: URL
    let left: URL
    let right: URL
    let adb: URL
    let pushLog: URL
    let phonePayload: URL
    let model: WorkspaceModel
    private let suite: String
    private let preferences: UserDefaults

    init(usbOutput: String = "List of devices attached\n") throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneBridge-workspace-\(UUID().uuidString)")
        left = root.appendingPathComponent("left"); right = root.appendingPathComponent("right")
        adb = root.appendingPathComponent("fake-adb"); pushLog = root.appendingPathComponent("push-log")
        phonePayload = root.appendingPathComponent("phone-payload")
        suite = "PhoneBridge-workspace-tests-\(UUID().uuidString)"
        preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: false)
        try Data("laptop payload".utf8).write(to: left.appendingPathComponent("laptop.txt"))
        try Data("drive payload".utf8).write(to: right.appendingPathComponent("drive.txt"))
        try Data("phone payload".utf8).write(to: phonePayload)
        let script = """
        #!/bin/sh
        if [ "$1" = devices ]; then printf 'List of devices attached\\nTEST123 device model:Fixture_Phone\\n'; exit 0; fi
        if [ "$3" = push ]; then printf '%s\\n' "$5" >> \(shellQuote(pushLog.path)); printf '1 file pushed. 10.0 MB/s\\n'; exit 0; fi
        if [ "$3" = pull ]; then /bin/cp \(shellQuote(phonePayload.path)) "$6/$(basename "$5")"; printf '1 file pulled. 10.0 MB/s\\n'; exit 0; fi
        if [ "$3" = shell ]; then
          case "$4" in
            if*) echo ABSENT ;;
            sm*) exit 0 ;;
            stat*|find*) echo 13 ;;
            *) printf 'F\\t/sdcard/phone.txt\\n' ;;
          esac
          exit 0
        fi
        exit 1
        """
        try script.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adb.path)
        let empty = try PropertyListSerialization.data(fromPropertyList: ["WholeDisks": [], "AllDisksAndPartitions": []], format: .xml, options: 0)
        let formatter = VolumeFormatModel(service: VolumeFormatService(execute: { args in
            guard args == ["list", "-plist", "external", "physical"] else { throw BridgeError.message("Unexpected fixture format command") }
            return empty
        }))
        model = WorkspaceModel(local: LocalCopyModel(leftFolder: left, rightFolder: right, preferences: preferences), phone: BridgeModel(verifyUSBTransfers: false), formatter: formatter, preferences: preferences, readUSB: { usbOutput })
    }

    func close() {
        preferences.removePersistentDomain(forName: suite)
        do { try FileManager.default.removeItem(at: root) } catch { XCTFail("Workspace fixture cleanup failed: \(error)") }
    }
}
