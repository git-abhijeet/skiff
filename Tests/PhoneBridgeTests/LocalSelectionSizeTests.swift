import XCTest
@testable import PhoneBridge

final class LocalSelectionSizeTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneBridge-size-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func preferences(_ label: String) throws -> (UserDefaults, String) {
        let suite = "PhoneBridge-size-\(label)-\(UUID().uuidString)"
        return (try XCTUnwrap(UserDefaults(suiteName: suite)), suite)
    }

    @MainActor
    private func settled(_ value: @autoclosure () -> String) async throws -> String {
        for _ in 0..<300 {
            if !value().contains("Calculating") { return value() }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return value()
    }

    @MainActor
    func testSizeCoversNestedHiddenFilesMultiSelectionAndZeroBytes() async throws {
        let root = try fixture()
        let (defaults, suite) = try preferences("totals")
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let left = root.appendingPathComponent("left")
        let folder = left.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: left.appendingPathComponent("empty"), withIntermediateDirectories: false)
        try Data(repeating: 1, count: 1500).write(to: folder.appendingPathComponent("nested/photo"))
        try Data(repeating: 2, count: 500).write(to: folder.appendingPathComponent(".hidden"))
        try Data(repeating: 3, count: 1000).write(to: left.appendingPathComponent("other.txt"))
        let model = LocalCopyModel(leftFolder: left, rightFolder: left, preferences: defaults)

        XCTAssertEqual(model.leftSelectionSize, "Select items to see size")
        let listedFolder = try XCTUnwrap(model.leftFiles.first { $0.name == "photos" })
        let listedFile = try XCTUnwrap(model.leftFiles.first { $0.name == "other.txt" })
        let listedEmpty = try XCTUnwrap(model.leftFiles.first { $0.name == "empty" })

        model.leftSelection = [listedFolder.path]
        XCTAssertEqual(model.leftSelectionSize, "Calculating size…")
        let settled1 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled1, "photos · 2 KB")

        model.leftSelection = [listedFolder.path, listedFile.path]
        let settled2 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled2, "2 selected · Total · 3 KB")

        model.leftSelection = [listedEmpty.path]
        let settled3 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled3, "empty · 0 bytes")

        model.leftSelection = []
        XCTAssertEqual(model.leftSelectionSize, "Select items to see size")
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.busy)
    }

    @MainActor
    func testClearNavigationAndNewSelectionNeverPublishStaleTotals() async throws {
        let root = try fixture()
        let (defaults, suite) = try preferences("stale")
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let left = root.appendingPathComponent("left"), other = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try Data(repeating: 1, count: 4000).write(to: left.appendingPathComponent("big.bin"))
        try Data(repeating: 2, count: 1000).write(to: left.appendingPathComponent("small.bin"))
        try Data(repeating: 3, count: 9000).write(to: other.appendingPathComponent("elsewhere.bin"))
        let model = LocalCopyModel(leftFolder: left, rightFolder: root, preferences: defaults)
        let big = try XCTUnwrap(model.leftFiles.first { $0.name == "big.bin" })
        let small = try XCTUnwrap(model.leftFiles.first { $0.name == "small.bin" })

        // Clearing the selection cancels the in-flight calculation and keeps the empty state.
        model.leftSelection = [big.path]
        model.leftSelection = []
        XCTAssertEqual(model.leftSelectionSize, "Select items to see size")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(model.leftSelectionSize, "Select items to see size")

        // A newer selection wins over the one it replaced.
        model.leftSelection = [big.path]
        model.leftSelection = [small.path]
        let settled4 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled4, "small.bin · 1 KB")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(model.leftSelectionSize, "small.bin · 1 KB")

        // Navigating away discards the previous folder's calculation.
        model.leftSelection = [big.path]
        model.navigate(other, left: true)
        XCTAssertEqual(model.leftSelectionSize, "Select items to see size")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(model.leftSelectionSize, "Select items to see size")
        let elsewhere = try XCTUnwrap(model.leftFiles.first { $0.name == "elsewhere.bin" })
        model.leftSelection = [elsewhere.path]
        let settled5 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled5, "elsewhere.bin · 9 KB")
    }

    @MainActor
    func testRefreshRecalculatesRetainedSelectionWhileUnchangedSelectionDoesNot() async throws {
        let root = try fixture()
        let (defaults, suite) = try preferences("refresh")
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let left = root.appendingPathComponent("left")
        let folder = left.appendingPathComponent("growing")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let payload = folder.appendingPathComponent("payload.bin")
        try Data(repeating: 1, count: 1500).write(to: payload)
        let model = LocalCopyModel(leftFolder: left, rightFolder: left, preferences: defaults)
        let listed = try XCTUnwrap(model.leftFiles.first { $0.name == "growing" })

        model.leftSelection = [listed.path]
        let settled6 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled6, "growing · 2 KB")

        // Re-assigning the identical selection is not a change and must not restart the calculation.
        model.leftSelection = [listed.path]
        XCTAssertEqual(model.leftSelectionSize, "growing · 2 KB")

        // The same selection over changed contents must be recalculated on refresh.
        try Data(repeating: 1, count: 5000).write(to: payload)
        model.refresh(left: true)
        XCTAssertEqual(model.leftSelection, [listed.path])
        XCTAssertEqual(model.leftSelectionSize, "Calculating size…")
        let settled7 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled7, "growing · 5 KB")

        // Refreshing unchanged contents still recalculates and lands on the same total.
        model.refresh(left: true)
        XCTAssertEqual(model.leftSelectionSize, "Calculating size…")
        let settled8 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled8, "growing · 5 KB")
    }

    @MainActor
    func testUnreadableSelectionReportsSizeUnavailableWithoutTransferError() async throws {
        let root = try fixture()
        let (defaults, suite) = try preferences("denied")
        let left = root.appendingPathComponent("left")
        let locked = left.appendingPathComponent("locked")
        let secret = locked.appendingPathComponent("secret")
        try FileManager.default.createDirectory(at: secret, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2000).write(to: secret.appendingPathComponent("inside.bin"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secret.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: secret.path)
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        if (try? FileManager.default.contentsOfDirectory(atPath: secret.path)) != nil {
            throw XCTSkip("Running with privileges that bypass POSIX permissions.")
        }
        let model = LocalCopyModel(leftFolder: left, rightFolder: left, preferences: defaults)
        let listed = try XCTUnwrap(model.leftFiles.first { $0.name == "locked" })

        model.leftSelection = [listed.path]
        let settledValue = try await settled(model.leftSelectionSize)
        XCTAssertTrue(settledValue.contains("Size unavailable"), settledValue)
        XCTAssertNil(model.errorMessage, "Size reads must not surface as transfer failures")
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.leftError)
    }

    @MainActor
    func testPanesCalculateIndependentlyAndCopyDoesNotDisturbSizes() async throws {
        let root = try fixture()
        let (defaults, suite) = try preferences("panes")
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let left = root.appendingPathComponent("left"), right = root.appendingPathComponent("right")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: false)
        try Data(repeating: 1, count: 2000).write(to: left.appendingPathComponent("source.bin"))
        try Data(repeating: 2, count: 7000).write(to: right.appendingPathComponent("target.bin"))
        let model = LocalCopyModel(leftFolder: left, rightFolder: right, preferences: defaults)
        let source = try XCTUnwrap(model.leftFiles.first { $0.name == "source.bin" })
        let target = try XCTUnwrap(model.rightFiles.first { $0.name == "target.bin" })

        model.leftSelection = [source.path]
        XCTAssertEqual(model.rightSelectionSize, "Select items to see size", "Left pane must not drive the right pane")
        model.rightSelection = [target.path]
        let settled9 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled9, "source.bin · 2 KB")
        let settled10 = try await settled(model.rightSelectionSize)
        XCTAssertEqual(settled10, "target.bin · 7 KB")

        model.rightSelection = []
        XCTAssertEqual(model.rightSelectionSize, "Select items to see size")
        XCTAssertEqual(model.leftSelectionSize, "source.bin · 2 KB")

        model.copySelected(fromLeft: true)
        for _ in 0..<1000 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.busy); XCTAssertNil(model.errorMessage); XCTAssertTrue(model.transferComplete)
        let settled11 = try await settled(model.leftSelectionSize)
        XCTAssertEqual(settled11, "source.bin · 2 KB")
        XCTAssertEqual(model.rightSelectionSize, "Select items to see size")
        XCTAssertEqual(try Data(contentsOf: right.appendingPathComponent("source.bin")).count, 2000)
    }
}
