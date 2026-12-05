import XCTest
@testable import Skiff

final class BridgeTests: XCTestCase {
    @MainActor func testCreateMacFolderRefreshesAndProtectsExistingContents() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = BridgeModel(); model.destination = root
        model.createFolder(named: "My photos 📷", phone: false, parent: root.path)
        for _ in 0..<500 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let created = root.appendingPathComponent("My photos 📷")
        XCTAssertTrue(model.localFiles.contains { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath() == created.resolvingSymlinksInPath() && $0.isDirectory })
        XCTAssertNil(model.errorMessage)
        let file = created.appendingPathComponent("keep.txt"); try Data("keep".utf8).write(to: file)
        model.createFolder(named: "My photos 📷", phone: false, parent: root.path)
        for _ in 0..<500 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(try String(contentsOf: file), "keep")
        model.errorMessage = nil
        model.createFolder(named: "../escape", phone: false, parent: root.path)
        XCTAssertNotNil(model.errorMessage); XCTAssertFalse(model.busy)
        model.errorMessage = nil
        model.createFolder(named: "Wrong destination", phone: false, parent: root.appendingPathComponent("other").path)
        XCTAssertNotNil(model.errorMessage); XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Wrong destination").path))
    }
    @MainActor func testCreatePhoneFolderQuotesNameAndRejectsDifferentDevice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let args = root.appendingPathComponent("args"); let executable = root.appendingPathComponent("fake-adb")
        let name = "Friend's photos; $HOME"
        let script = """
        #!/bin/sh
        case "$4" in
          mkdir*) printf '%s' "$4" > \(shellQuote(args.path)) ;;
          *) printf 'D\\t/sdcard/Friend photos\\n' ;;
        esac
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        setenv("SKIFF_ADB", executable.path, 1); defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(); model.serial = "TEST123"; model.remotePath = "/sdcard"
        model.createFolder(named: name, phone: true, parent: "/sdcard", device: "TEST123")
        for _ in 0..<500 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(try String(contentsOf: args), "mkdir -- " + shellQuote("/sdcard/" + name))
        XCTAssertTrue(model.files.contains { $0.isDirectory }); XCTAssertNil(model.errorMessage)
        model.createFolder(named: "Wrong device", phone: true, parent: "/sdcard", device: "OTHER")
        XCTAssertNotNil(model.errorMessage); XCTAssertFalse(model.busy)
        XCTAssertEqual(try String(contentsOf: args), "mkdir -- " + shellQuote("/sdcard/" + name))
    }

    @MainActor func testSelectedMacFolderSizeIncludesHiddenAndNestedFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(repeating: 1, count: 1500).write(to: folder.appendingPathComponent("nested/photo"))
        try Data(repeating: 2, count: 500).write(to: folder.appendingPathComponent(".hidden"))
        let other = root.appendingPathComponent("other.txt")
        try Data(repeating: 3, count: 1000).write(to: other)
        let model = BridgeModel(); model.destination = root; model.refreshLocal()
        let listedFolder = try XCTUnwrap(model.localFiles.first(where: { $0.name == "photos" }))
        let listedFile = try XCTUnwrap(model.localFiles.first(where: { $0.name == "other.txt" }))
        model.localSelection = [listedFolder.path]
        for _ in 0..<200 {
            if !model.macSelectionSize.contains("Calculating") { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.macSelectionSize, "photos · 2 KB")
        model.localSelection = [listedFolder.path, listedFile.path]
        for _ in 0..<200 {
            if !model.macSelectionSize.contains("Calculating") { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.macSelectionSize, "2 selected · Total · 3 KB")
        model.localSelection = []
        XCTAssertEqual(model.macSelectionSize, "Select items to see size")
    }

    @MainActor func testPhoneSizeIgnoresOldSelectionAndReportsEmptyFolderAndReadFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("fake-adb")
        let script = """
        #!/bin/sh
        case "$4" in
          *slow*) exec /bin/sleep 10 ;;
          *empty*) exit 0 ;;
          *denied*) echo 'Permission denied' >&2; exit 1 ;;
          *) printf '1500\\n500\\n' ;;
        esac
        """
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(); model.serial = "FIXTURE"
        model.files = ["slow", "photos", "empty", "denied"].map { PhoneFile(path: "/sdcard/" + $0, isDirectory: true) }
        model.selection = ["/sdcard/slow"]
        try await Task.sleep(nanoseconds: 250_000_000)
        model.selection = ["/sdcard/photos"]
        for _ in 0..<200 {
            if !model.phoneSelectionSize.contains("Calculating") { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.phoneSelectionSize, "photos · 2 KB")
        model.selection = ["/sdcard/empty"]
        for _ in 0..<200 {
            if !model.phoneSelectionSize.contains("Calculating") { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.phoneSelectionSize, "empty · 0 bytes")
        model.selection = ["/sdcard/denied"]
        for _ in 0..<200 {
            if !model.phoneSelectionSize.contains("Calculating") { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.phoneSelectionSize.contains("Size unavailable"))
        XCTAssertNil(model.errorMessage, "Size reads must not trigger a transfer error")
    }

    @MainActor func testSwitchToCardDuringCopyAndQueueCardFileWithoutChangingActiveSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("fake-adb")
        let events = root.appendingPathComponent("events")
        let release = root.appendingPathComponent("release")
        let script = """
        #!/bin/sh
        if [ "$3" = shell ]; then
          case "$4" in
            stat*|find*) echo 6 ;;
            *) printf 'F\\t/storage/ABCD-1234/card.txt\\n' ;;
          esac
          exit 0
        fi
        printf '%s\\n' "$5" >> \(shellQuote(events.path))
        case "$5" in */internal.txt) while [ ! -f \(shellQuote(release.path)) ]; do sleep 0.02; done ;; esac
        printf sample > "$6/$(basename "$5")"
        """
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(verifyUSBTransfers: false); model.serial = "FIXTURE"
        model.storages = PhoneStorage.discover(from: "public:1 mounted ABCD-1234")
        let internalTarget = root.appendingPathComponent("internal-output")
        let cardTarget = root.appendingPathComponent("card-output")
        model.download(entries: [PhoneFile(path: "/sdcard/internal.txt", isDirectory: false)], into: internalTarget)
        try await Task.sleep(nanoseconds: 150_000_000)
        model.selectedStorage = "/storage/ABCD-1234"
        model.switchStorage()
        for _ in 0..<500 {
            if !model.browsingPhone { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.transferring)
        XCTAssertTrue(model.busy)
        XCTAssertEqual(model.transferName, "internal.txt")
        XCTAssertEqual(model.remotePath, "/storage/ABCD-1234")
        XCTAssertTrue(model.status.contains("Copying"))
        XCTAssertEqual(model.files.map(\.path), ["/storage/ABCD-1234/card.txt"])
        model.download(entries: model.files, into: cardTarget)
        XCTAssertEqual(model.queuedJobs.count, 1)
        try Data().write(to: release)
        for _ in 0..<500 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(try String(contentsOf: events), "/sdcard/internal.txt\n/storage/ABCD-1234/card.txt\n")
        XCTAssertEqual(try String(contentsOf: internalTarget.appendingPathComponent("internal.txt")), "sample")
        XCTAssertEqual(try String(contentsOf: cardTarget.appendingPathComponent("card.txt")), "sample")
    }

    @MainActor func testStaleCardListingCannotReplaceInternalListingOrBreakCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("fake-adb")
        let script = """
        #!/bin/sh
        if [ "$3" = shell ]; then
          case "$4" in
            stat*) echo 6 ;;
            *ABCD-1234*) sleep 0.3; printf 'F\\t/storage/ABCD-1234/card.txt\\n' ;;
            *) printf 'F\\t/sdcard/internal.txt\\n' ;;
          esac
          exit 0
        fi
        exec /bin/sleep 10
        """
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(verifyUSBTransfers: false); model.serial = "FIXTURE"
        model.storages = PhoneStorage.discover(from: "public:1 mounted ABCD-1234")
        model.download(entries: [PhoneFile(path: "/sdcard/internal.txt", isDirectory: false)], into: root.appendingPathComponent("output"))
        try await Task.sleep(nanoseconds: 150_000_000)
        model.selectedStorage = "/storage/ABCD-1234"; model.switchStorage()
        try await Task.sleep(nanoseconds: 50_000_000)
        model.selectedStorage = "/sdcard"; model.switchStorage()
        for _ in 0..<500 {
            if !model.browsingPhone { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(model.remotePath, "/sdcard")
        XCTAssertEqual(model.files.map(\.path), ["/sdcard/internal.txt"])
        XCTAssertFalse(model.browsingPhone)
        XCTAssertTrue(model.busy)
        model.cancel()
        for _ in 0..<200 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.busy, "Cancel must still terminate the copy after independent browser reads")
        XCTAssertTrue(model.errorMessage?.contains("cancelled") == true)
    }

    @MainActor func testQueueRunsInOrderWithCapturedDestinationsAndCanRemoveWaitingJob() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("fake-adb")
        let events = root.appendingPathComponent("events")
        let script = """
        #!/bin/sh
        if [ "$3" = shell ]; then echo 6; exit 0; fi
        printf '%s\\n' "$5" >> \(shellQuote(events.path))
        sleep 0.4
        printf sample > "$6/$(basename "$5")"
        """
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(verifyUSBTransfers: false); model.serial = "FIXTURE"
        let first = root.appendingPathComponent("first-target")
        let second = root.appendingPathComponent("second-target")
        let removed = root.appendingPathComponent("removed-target")
        model.download(entries: [PhoneFile(path: "/sdcard/first.txt", isDirectory: false)], into: first)
        model.download(entries: [PhoneFile(path: "/sdcard/second.txt", isDirectory: false)], into: second)
        model.download(entries: [PhoneFile(path: "/sdcard/removed.txt", isDirectory: false)], into: removed)
        XCTAssertTrue(model.transferring)
        XCTAssertTrue(model.canAddTransfer)
        XCTAssertEqual(model.queuedJobs.count, 2)
        model.removeQueuedJob(model.queuedJobs.last!.id)
        for _ in 0..<500 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.queuedJobs.isEmpty)
        XCTAssertEqual(try String(contentsOf: events), "/sdcard/first.txt\n/sdcard/second.txt\n")
        XCTAssertEqual(try String(contentsOf: first.appendingPathComponent("first.txt")), "sample")
        XCTAssertEqual(try String(contentsOf: second.appendingPathComponent("second.txt")), "sample")
        XCTAssertFalse(FileManager.default.fileExists(atPath: removed.path))
    }

    @MainActor func testCancellationPausesWaitingQueueAndResumeRunsNextCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("fake-adb")
        let target = root.appendingPathComponent("output")
        let script = """
        #!/bin/sh
        if [ "$3" = shell ]; then echo 6; exit 0; fi
        case "$5" in *first.txt) exec /bin/sleep 10 ;; esac
        printf sample > "$6/second.txt"
        """
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(verifyUSBTransfers: false); model.serial = "FIXTURE"
        model.download(entries: [PhoneFile(path: "/sdcard/first.txt", isDirectory: false)], into: target)
        model.download(entries: [PhoneFile(path: "/sdcard/second.txt", isDirectory: false)], into: target)
        try await Task.sleep(nanoseconds: 200_000_000)
        model.cancel()
        for _ in 0..<300 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.queuePaused)
        XCTAssertEqual(model.queuedJobs.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("second.txt").path))
        model.serial = "OTHER_PHONE"
        model.resumeQueue()
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.queuePaused)
        XCTAssertEqual(model.queuedJobs.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("second.txt").path))
        model.serial = "FIXTURE"
        model.resumeQueue()
        for _ in 0..<300 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.queuePaused)
        XCTAssertTrue(model.canAddTransfer)
        XCTAssertTrue(model.transferComplete)
        XCTAssertTrue(model.queuedJobs.isEmpty)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("second.txt")), "sample")
    }

    @MainActor func testPhonePaneShowsFirstItemWhileNextUploadRuns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.txt")
        let second = root.appendingPathComponent("second.txt")
        try "one".write(to: first, atomically: true, encoding: .utf8)
        try "two".write(to: second, atomically: true, encoding: .utf8)
        let fixture = root.appendingPathComponent("fake-adb")
        let marker = root.appendingPathComponent("copied")
        let script = """
        #!/bin/sh
        if [ "$3" = push ]; then
          case "$4" in *second.txt) sleep 1.2 ;; esac
          touch \(shellQuote(marker.path))
        else
          case "$4" in
            if*) echo ABSENT ;;
            *) if [ -f \(shellQuote(marker.path)) ]; then printf 'F\\t/sdcard/first.txt\\n'; fi ;;
          esac
        fi
        """
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(verifyUSBTransfers: false); model.serial = "FIXTURE"
        model.upload(urls: [first, second], into: "/sdcard")
        var appearedWhileCopying = false
        for _ in 0..<300 {
            if model.busy && model.transferItem == 2 && model.files.contains(where: { $0.name == "first.txt" }) { appearedWhileCopying = true }
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(appearedWhileCopying)
        XCTAssertTrue(model.transferComplete)
        XCTAssertNil(model.errorMessage)
    }

    @MainActor func testMacPaneRefreshesBeforeDownloadFinishes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("fake-adb")
        let target = root.appendingPathComponent("output")
        let script = """
        #!/bin/sh
        if [ "$3" = shell ]; then echo 10; exit 0; fi
        printf sample > "$6/.copied-photo"
        printf '[ 50%%] copying\\r' >&2
        sleep 1.5
        printf '[100%%] done\\n' >&2
        """
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(verifyUSBTransfers: false); model.serial = "FIXTURE"; model.destination = target
        model.download(entries: [PhoneFile(path: "/sdcard/.copied-photo", isDirectory: false)], into: target)
        var appearedWhileCopying = false
        for _ in 0..<300 {
            if model.busy && model.localFiles.contains(where: { $0.name == ".copied-photo" }) { appearedWhileCopying = true }
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(appearedWhileCopying)
        XCTAssertTrue(model.transferComplete)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.localFiles.map(\.name), [".copied-photo"])
    }

    @MainActor func testMacBrowserShowsCopiedDotFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".new4"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "photo".write(to: root.appendingPathComponent(".new4/photo.txt"), atomically: true, encoding: .utf8)
        try Data().write(to: root.appendingPathComponent(".DS_Store"))
        let model = BridgeModel(); model.destination = root
        model.refreshLocal()
        XCTAssertEqual(model.localFiles.map(\.name), [".new4"])
        XCTAssertTrue(model.localFiles.first?.isDirectory == true)
    }

    func testLiveSpeedUsesRecentProgressAndFallsToZeroWhenStalled() {
        var meter = LiveTransferSpeed(totalBytes: 160_000_000, startedAt: 0)
        XCTAssertNil(meter.sample(fraction: 0, at: 0.1))
        XCTAssertEqual(meter.sample(fraction: 0.25, at: 1), 40)
        XCTAssertEqual(meter.sample(fraction: 0.5, at: 2), 40)
        XCTAssertEqual(meter.sample(fraction: 0.5, at: 3), 20)
        XCTAssertEqual(meter.sample(fraction: 0.5, at: 4), 0)
        XCTAssertEqual(meter.sample(fraction: 0.4, at: 5), 0)
    }

    func testLiveSpeedDoesNotInventRateForEmptyItem() {
        var meter = LiveTransferSpeed(totalBytes: 0, startedAt: 0)
        XCTAssertNil(meter.sample(fraction: 1, at: 1))
    }

    func testTransferSizeIncludesNestedAndHiddenFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(repeating: 1, count: 1500).write(to: root.appendingPathComponent("nested/file"))
        try Data(repeating: 2, count: 500).write(to: root.appendingPathComponent(".hidden"))
        XCTAssertEqual(try localTransferBytes(root), 2000)
    }

    func testManifestIgnoresAppleDoubleMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0x00, 0x05, 0x16, 0x07, 0x01]).write(to: root.appendingPathComponent("._metadata"))

        let paths = try TransferManifest.local(at: root).entries.map(\.relativePath)

        XCTAssertFalse(paths.contains("._metadata"))
    }

    @MainActor func testDeleteOnlySelectedFixtureAndQuotesFilename() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("fake-adb")
        try "#!/bin/sh\n/bin/sh -c \"$4\"\n".write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        let folder = root.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let selected = folder.appendingPathComponent("Camera's $(echo BAD); holiday")
        let kept = folder.appendingPathComponent("keep.txt")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        try "sample".write(to: selected.appendingPathComponent("photo.txt"), atomically: true, encoding: .utf8)
        try "keep".write(to: kept, atomically: true, encoding: .utf8)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(); model.serial = "FIXTURE"
        model.remotePath = folder.path
        model.files = [PhoneFile(path: selected.path, isDirectory: true), PhoneFile(path: kept.path, isDirectory: false)]
        model.delete(entries: [model.files[0]], phone: true, device: "FIXTURE")
        for _ in 0..<200 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: selected.path))
        XCTAssertEqual(try String(contentsOf: kept), "keep")
        XCTAssertEqual(model.files.map(\.path), [kept.path])
        XCTAssertTrue(model.status.contains("Deleted 1"))
    }

    @MainActor func testDeleteRejectsStorageRootAndDifferentDevice() {
        let model = BridgeModel(); model.serial = "FIXTURE"
        let root = PhoneFile(path: "/sdcard", isDirectory: true)
        model.files = [root]
        model.delete(entries: [root], phone: true, device: "FIXTURE")
        XCTAssertFalse(model.busy)
        XCTAssertNotNil(model.errorMessage)
        model.errorMessage = nil
        let child = PhoneFile(path: "/sdcard/photo.jpg", isDirectory: false)
        model.files = [child]
        model.delete(entries: [child], phone: true, device: "OTHER")
        XCTAssertFalse(model.busy)
        XCTAssertNotNil(model.errorMessage)
    }

    @MainActor func testDeleteRejectsUnlistedMacFile() {
        let model = BridgeModel()
        model.delete(entries: [PhoneFile(path: "/tmp/unlisted.txt", isDirectory: false)], phone: false, device: "")
        XCTAssertFalse(model.busy)
        XCTAssertNotNil(model.errorMessage)
    }

    @MainActor func testPercentageReachesUIBeforeCopyFinishes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = root.appendingPathComponent("fake-adb")
        let target = root.appendingPathComponent("output")
        let script = """
        #!/bin/sh
        if [ "$3" = shell ]; then echo 16000000; exit 0; fi
        if [ ! -t 2 ] || [ "$TERM" != xterm-256color ]; then exit 1; fi
        printf '[ 25%%] copying\\r' >&2
        sleep 0.4
        printf '[ 75%%] copying\\r' >&2
        sleep 0.4
        printf sample > "$6/photo.jpg"
        """
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB"); try? FileManager.default.removeItem(at: root) }
        let model = BridgeModel(verifyUSBTransfers: false); model.serial = "TEST123"
        model.download(entries: [PhoneFile(path: "/sdcard/photo.jpg", isDirectory: false)], into: target)
        var sawLivePercentage = false
        var sawLiveSpeed = false
        for _ in 0..<300 {
            if model.busy, let fraction = model.progress, fraction > 0 && fraction < 1 { sawLivePercentage = true }
            if model.busy, let speed = model.speedMBps, speed > 0, !model.speedIsAverage { sawLiveSpeed = true }
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(sawLiveSpeed)
        XCTAssertTrue(sawLivePercentage)
        XCTAssertTrue(model.transferComplete)
        XCTAssertEqual(model.progress, 1)
    }

    func testProgressHandlesSplitChunksAndFolderPercentages() {
        var parser = TransferProgressParser()
        XCTAssertNil(parser.consume("[ 2"))
        XCTAssertEqual(parser.consume("5%] /sdcard/DCIM/video.mp4: 60%"), 0.25)
        XCTAssertEqual(parser.consume("\r[ 80%] /sdcard/DCIM/other.mp4: 10%"), 0.8)
        XCTAssertEqual(parser.consume("\r[100%] complete"), 1)
    }

    @MainActor func testFullByteProgressWaitsForVerification() {
        XCTAssertEqual(BridgeModel.itemFraction(0.5), 0.5)
        XCTAssertEqual(BridgeModel.itemFraction(1), 0.99)
        let model = BridgeModel(verifyUSBTransfers: false)
        model.transferring = true
        model.prepareItem("video.mp4", index: 0, count: 1)
        model.receiveProgress("[ 40%] video.mp4")
        XCTAssertEqual(model.progress, 0.4)
        model.receiveProgress("\r[100%] video.mp4")
        XCTAssertEqual(model.progress, 0.99, "A full bar must wait until the copy is verified")
        XCTAssertEqual(model.status, "Checking video.mp4…")
    }

    func testTransferRunnerUsesTerminalForLiveProgress() throws {
        let output = try CommandRunner().run("/bin/sh", ["-c", "if [ -t 2 ] && [ \"$TERM\" = xterm-256color ]; then printf '[ 25%%] copying\\r[100%%] done\\n' >&2; else echo NO_TERMINAL; exit 1; fi"], output: { _ in })
        XCTAssertTrue(output.contains("[ 25%]"))
        XCTAssertTrue(output.contains("[100%]"))
    }

    @MainActor func testRealUSBShowsLiveSpeedBeforeFinishing() async throws {
        guard let executable = ProcessInfo.processInfo.environment["SKIFF_REAL_ADB"],
              let serial = ProcessInfo.processInfo.environment["SKIFF_REAL_SERIAL"] else {
            throw XCTSkip("Explicit USB integration opt-in required.")
        }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("Skiff-speed-" + UUID().uuidString)
        let remote = "/sdcard/.skiff-speed-" + UUID().uuidString + ".bin"
        let runner = CommandRunner()
        _ = try runner.run(executable, ["-s", serial, "shell", "head -c 67108864 /dev/urandom > \(shellQuote(remote))"])
        defer {
            _ = try? runner.run(executable, ["-s", serial, "shell", "rm -f \(shellQuote(remote))"])
            try? FileManager.default.removeItem(at: target)
        }
        setenv("SKIFF_ADB", executable, 1)
        defer { unsetenv("SKIFF_ADB") }
        let model = BridgeModel(); model.serial = serial
        model.download(entries: [PhoneFile(path: remote, isDirectory: false)], into: target)
        var observed: Double?
        for _ in 0..<3000 {
            if model.busy, !model.speedIsAverage, let speed = model.speedMBps, speed > 0 { observed = speed }
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.transferComplete)
        XCTAssertNotNil(observed, "Speed must appear while the real USB copy is still running")
        XCTAssertTrue(model.speedIsAverage)
        XCTAssertEqual(try target.appendingPathComponent((remote as NSString).lastPathComponent).resourceValues(forKeys: [.fileSizeKey]).fileSize, 67108864)
        print("Observed live speed: \(observed ?? 0) MB/s; final average: \(model.speedMBps ?? 0) MB/s")
    }

    func testRealADBReportsPercentageOverUSB() throws {
        guard let executable = ProcessInfo.processInfo.environment["SKIFF_REAL_ADB"],
              let serial = ProcessInfo.processInfo.environment["SKIFF_REAL_SERIAL"] else {
            throw XCTSkip("Set explicit ADB path and serial to run the real USB integration check.")
        }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("Skiff-progress-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: target) }
        let remote = "/sdcard/.skiff-progress-test-" + UUID().uuidString + ".bin"
        let runner = CommandRunner()
        // A fresh temporary file avoids reading private user data or protected system binaries.
        _ = try runner.run(executable, ["-s", serial, "shell", "head -c 16777216 /dev/urandom > \(shellQuote(remote))"])
        defer { _ = try? runner.run(executable, ["-s", serial, "shell", "rm -f \(shellQuote(remote))"]) }
        let output = try runner.run(executable, ["-s", serial, "pull", remote, target.path], output: { _ in })
        var parser = TransferProgressParser()
        XCTAssertNotNil(parser.consume(output), "ADB must emit real progress, not just its final summary: \(output)")
        XCTAssertEqual(try target.appendingPathComponent((remote as NSString).lastPathComponent).resourceValues(forKeys: [.fileSizeKey]).fileSize, 16777216)
        print("Real ADB transfer output: \(output)")
    }

    @MainActor func testVerifiedUSBUploadRecreatesEmptyDirectories() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("Folder with spaces")
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("empty/nested"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let name = source.lastPathComponent
        let remoteManifest = [
            "D\t\(name)",
            "D\t\(name)/empty",
            "D\t\(name)/empty/nested"
        ].joined(separator: "\u{0}") + "\u{0}"
        var directoryCommand: String?
        var manifestRequests = 0
        let service = USBTransferService(
            serial: "TEST123",
            execute: { arguments, _ in
                guard arguments.count >= 4 else { return "" }
                if arguments[2] == "push" { return "pushed" }
                let script = arguments[3]
                if script.hasPrefix("set -e; ") {
                    directoryCommand = script
                    return ""
                }
                if script.contains("find \"$base\"") {
                    guard directoryCommand != nil else {
                        throw BridgeError.message("Remote verification ran before empty directories were recreated.")
                    }
                    manifestRequests += 1
                    return remoteManifest
                }
                return ""
            },
            maintenanceExecute: { _ in "" },
            checkCancellation: {}
        )

        _ = try await service.upload(localURL: source, into: "/sdcard/Download")

        XCTAssertEqual(manifestRequests, 2)
        XCTAssertTrue(directoryCommand?.contains("Folder with spaces/empty") == true)
        XCTAssertTrue(directoryCommand?.contains("Folder with spaces/empty/nested") == true)
    }

    @MainActor func testRealVerifiedUSBRoundTripToExternalVolumePreservesSHA256() async throws {
        guard let executable = ProcessInfo.processInfo.environment["SKIFF_REAL_ADB"],
              let serial = ProcessInfo.processInfo.environment["SKIFF_REAL_SERIAL"],
              let volume = ProcessInfo.processInfo.environment["SKIFF_REAL_EXTERNAL_VOLUME"] else {
            throw XCTSkip("Set the explicit ADB path, serial and disposable external-volume path to run this check.")
        }
        let volumeURL = URL(fileURLWithPath: volume, isDirectory: true)
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: volumeURL.path, isDirectory: &directory), directory.boolValue,
              FileManager.default.isWritableFile(atPath: volumeURL.path) else {
            XCTFail("The opted-in external volume is unavailable or read only: \(volume)")
            return
        }
        let id = UUID().uuidString
        let root = volumeURL.appendingPathComponent(".skiff-usb-test-\(id)", isDirectory: true)
        let remoteDownload = "/sdcard/Download/.skiff-usb-download-\(id)"
        let upload = root.appendingPathComponent("Skiff upload test \(id)", isDirectory: true)
        let remoteUpload = "/sdcard/Download/" + upload.lastPathComponent
        let runner = CommandRunner()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            _ = try? runner.run(executable, ["-s", serial, "shell", "rm -rf -- \(shellQuote(remoteDownload)) \(shellQuote(remoteUpload))"])
            try? FileManager.default.removeItem(at: root)
        }
        _ = try runner.run(executable, ["-s", serial, "shell", "mkdir -- \(shellQuote(remoteDownload)); mkdir -- \(shellQuote(remoteDownload + "/empty")); head -c 8388608 /dev/urandom > \(shellQuote(remoteDownload + "/.hidden.bin"))"])

        let transferRunner = CommandRunner()
        let maintenanceRunner = CommandRunner()
        let service = USBTransferService(
            serial: serial,
            execute: { arguments, report in
                try await Task.detached {
                    if report {
                        return try transferRunner.run(executable, arguments, output: { _ in })
                    }
                    return try transferRunner.run(executable, arguments)
                }.value
            },
            maintenanceExecute: { arguments in
                try await Task.detached { try maintenanceRunner.run(executable, arguments) }.value
            },
            checkCancellation: {}
        )
        _ = try await service.download(remotePath: remoteDownload, into: root)
        let downloaded = root.appendingPathComponent((remoteDownload as NSString).lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloaded.appendingPathComponent("empty").path))
        XCTAssertEqual(try downloaded.appendingPathComponent(".hidden.bin").resourceValues(forKeys: [.fileSizeKey]).fileSize, 8 * 1024 * 1024)

        try FileManager.default.createDirectory(at: upload.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try Data(repeating: 0xA5, count: 8 * 1024 * 1024).write(to: upload.appendingPathComponent(".hidden.bin"))
        let expectedUpload = try TransferManifest.local(at: upload)
        _ = try await service.upload(localURL: upload, into: "/sdcard/Download")
        let remoteOutput = try runner.run(executable, ["-s", serial, "shell", try TransferManifest.remoteScript(for: remoteUpload)])
        XCTAssertEqual(try TransferManifest.parseRemote(remoteOutput, rootName: upload.lastPathComponent), expectedUpload)

        let localStages = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".skiff-stage-") }
        XCTAssertTrue(localStages.isEmpty)
        let remoteStages = try runner.run(executable, ["-s", serial, "shell", "find /sdcard/Download -maxdepth 1 -name '.skiff-stage-*' -print"])
        XCTAssertTrue(remoteStages.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func testCancellationTerminatesTransferTerminal() async throws {
        let runner = CommandRunner()
        let task = Task.detached { try runner.run("/bin/sleep", ["10"], output: { _ in }) }
        try await Task.sleep(nanoseconds: 200_000_000)
        runner.cancel()
        do { _ = try await task.value; XCTFail("Cancelled transfer should fail") }
        catch { XCTAssertTrue(error.localizedDescription.contains("cancelled")) }
    }

    func testMountedMemoryCardIsSeparateFromInternalStorage() {
        let storages = PhoneStorage.discover(from: "public:179,1 mounted EED2-A2C1\npublic:8,1 unmounted 1111-2222\nprivate:179,2 mounted null\n")
        XCTAssertEqual(storages.map(\.id), ["/sdcard", "/storage/EED2-A2C1"])
        XCTAssertEqual(storages.map(\.name), ["Internal storage", "Memory card"])
    }

    func testStorageDiscoveryRejectsInvalidAndDuplicateMounts() {
        let storages = PhoneStorage.discover(from: "public:1 mounted ../../secret\npublic:2 mounted null\npublic:3 mounted ABCD-1234\npublic:4 mounted ABCD-1234\npublic:5 mounted_ro 5678-ABCD\n")
        XCTAssertEqual(storages.map(\.id), ["/sdcard", "/storage/ABCD-1234", "/storage/5678-ABCD"])
        XCTAssertEqual(storages.last?.name, "Memory card 2 (read only)")
    }

    @MainActor func testMemoryCardSwitchUsesItsOwnRootAndClearsSelection() async throws {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try "#!/bin/sh\nprintf 'D\\t/storage/EED2-A2C1/Camera\\n'\n".write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB"); try? FileManager.default.removeItem(at: fixture) }
        let model = BridgeModel(); model.serial = "TEST123"
        model.storages = PhoneStorage.discover(from: "public:179,1 mounted EED2-A2C1")
        model.selection = ["/sdcard/DCIM"]
        model.selectedStorage = "/storage/EED2-A2C1"
        model.switchStorage()
        for _ in 0..<200 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.remotePath, "/storage/EED2-A2C1")
        XCTAssertEqual(model.files.first?.path, "/storage/EED2-A2C1/Camera")
        XCTAssertTrue(model.selection.isEmpty)
        model.navigate("/storage")
        XCTAssertEqual(model.remotePath, "/storage/EED2-A2C1")
        XCTAssertFalse(model.busy)
    }

    @MainActor func testPhoneDragCopiesIntoDroppedFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = root.appendingPathComponent("fake-adb")
        let target = root.appendingPathComponent("dropped folder")
        try "#!/bin/sh\nprintf copied > \"$6/photo.jpg\"\n".write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB"); try? FileManager.default.removeItem(at: root) }
        let model = BridgeModel(verifyUSBTransfers: false)
        model.serial = "TEST123"
        let entry = PhoneFile(path: "/sdcard/photo.jpg", isDirectory: false)
        model.files = [entry]
        let provider = model.dragProvider(entry, phone: true)
        XCTAssertTrue(model.acceptPhoneDrop([provider], into: target))
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: target.appendingPathComponent("photo.jpg").path), !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("photo.jpg"), encoding: .utf8), "copied")
        XCTAssertNil(model.errorMessage)
    }

    @MainActor func testMacDragCopiesToChosenPhoneFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = root.appendingPathComponent("fake-adb")
        let source = root.appendingPathComponent("holiday photo.jpg")
        let arguments = root.appendingPathComponent("args")
        try "sample".write(to: source, atomically: true, encoding: .utf8)
        let script = """
        #!/bin/sh
        if [ "$3" = push ]; then
          printf '%s\\n%s' "$4" "$5" > \(shellQuote(arguments.path))
        elif [ "$3" = shell ]; then
          case "$4" in if*) echo ABSENT ;; esac
        fi
        """
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB"); try? FileManager.default.removeItem(at: root) }
        let model = BridgeModel(verifyUSBTransfers: false); model.serial = "TEST123"
        let entry = PhoneFile(path: source.path, isDirectory: false)
        model.localFiles = [entry]
        let provider = model.dragProvider(entry, phone: false)
        XCTAssertTrue(model.acceptMacDrop([provider], into: "/sdcard/My Photos"))
        for _ in 0..<500 {
            if FileManager.default.fileExists(atPath: arguments.path), !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(try String(contentsOf: arguments, encoding: .utf8), source.path + "\n/sdcard/My Photos/")
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "sample")
        XCTAssertNil(model.errorMessage)
    }

    @MainActor func testDownloadBlocksOverwriteAndPreservesExistingFile() async throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: target) }
        let existing = target.appendingPathComponent("photo.jpg")
        try "original data".write(to: existing, atomically: true, encoding: .utf8)
        let model = BridgeModel()
        model.serial = "TEST123"
        model.destination = target
        model.files = [PhoneFile(path: "/sdcard/photo.jpg", isDirectory: false)]
        model.selection = ["/sdcard/photo.jpg"]
        model.download()
        for _ in 0..<200 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.errorMessage?.contains("already exists") == true)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "original data")
    }

    @MainActor func testDownloadCopiesIntoChosenFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = root.appendingPathComponent("fake-adb")
        let target = root.appendingPathComponent("destination with spaces")
        let contents = """
        #!/bin/sh
        if [ "$3" = pull ]; then
          printf 'copied data' > "$6/photo.jpg"
          printf '1 file pulled. 20.0 MB/s\\n'
        else
          exit 1
        fi
        """
        try contents.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB"); try? FileManager.default.removeItem(at: root) }
        let model = BridgeModel(verifyUSBTransfers: false)
        model.serial = "TEST123"; model.destination = target
        model.files = [PhoneFile(path: "/sdcard/photo.jpg", isDirectory: false)]
        model.selection = ["/sdcard/photo.jpg"]
        model.download()
        for _ in 0..<200 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("photo.jpg"), encoding: .utf8), "copied data")
        XCTAssertTrue(model.status.contains("Finished"))
        XCTAssertTrue(model.activity.contains("20.0 MB/s"))
    }

    func testRemotePathQuotingDoesNotExecuteShellContent() throws {
        let path = "/sdcard/Camera's holiday; $(echo BAD) `echo BAD`"
        let output = try CommandRunner().run("/bin/sh", ["-c", "printf '%s' \(shellQuote(path))"])
        XCTAssertEqual(output, path)
    }

    func testRunnerDrainsLargeOutputWithoutDeadlock() throws {
        let output = try CommandRunner().run("/usr/bin/head", ["-c", "1048576", "/dev/zero"])
        XCTAssertEqual(output.utf8.count, 1048576)
    }

    func testFailedCommandSurfacesDeviceError() {
        XCTAssertThrowsError(try CommandRunner().run("/bin/sh", ["-c", "echo 'device disconnected' >&2; exit 1"])) { error in
            XCTAssertTrue(error.localizedDescription.contains("device disconnected"))
        }
    }

    func testCancellationPreventsNextCommandAndCanReset() throws {
        let runner = CommandRunner()
        runner.cancel()
        XCTAssertThrowsError(try runner.run("/usr/bin/true", []))
        runner.resetCancellation()
        XCTAssertEqual(try runner.run("/usr/bin/true", []), "")
    }

    func testCancellationTerminatesActiveProcess() async throws {
        let runner = CommandRunner()
        let task = Task.detached { try runner.run("/bin/sleep", ["10"]) }
        try await Task.sleep(nanoseconds: 200_000_000)
        runner.cancel()
        do { _ = try await task.value; XCTFail("Cancelled process should fail") }
        catch { XCTAssertTrue(error.localizedDescription.contains("cancelled")) }
    }

    @MainActor func testAuthorizedDeviceAndFolderListing() async throws {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let contents = """
        #!/bin/sh
        if [ "$1" = devices ]; then
          printf 'List of devices attached\\nTEST123 device product:poco model:POCO_X4_Pro_5G transport_id:1\\n'
        else
          printf 'F\\t/sdcard/hello world.txt\\nD\\t/sdcard/DCIM\\n'
        fi
        """
        try contents.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB"); try? FileManager.default.removeItem(at: fixture) }
        let model = BridgeModel()
        model.connect()
        for _ in 0..<200 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.serial, "TEST123")
        XCTAssertEqual(model.phones.first?.name, "POCO X4 Pro 5G")
        XCTAssertEqual(model.files.map(\.name), ["DCIM", "hello world.txt"])
        XCTAssertTrue(model.files.first?.isDirectory == true)
    }

    @MainActor func testUnauthorizedPhoneGetsActionableMessage() async throws {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try "#!/bin/sh\nprintf 'List of devices attached\\nTEST123 unauthorized\\n'\n".write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        setenv("SKIFF_ADB", fixture.path, 1)
        defer { unsetenv("SKIFF_ADB"); try? FileManager.default.removeItem(at: fixture) }
        let model = BridgeModel()
        model.connect()
        for _ in 0..<200 {
            if !model.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.phones.isEmpty)
        XCTAssertTrue(model.status.contains("Allow USB debugging"))
    }
}
