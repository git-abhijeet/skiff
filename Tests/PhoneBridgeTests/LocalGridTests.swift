import XCTest
@testable import PhoneBridge

final class LocalGridTests: XCTestCase {
    @MainActor
    func testPaneLayoutsPersistIndependentlyWithoutChangingPhonePreferences() throws {
        let suite = "PhoneBridge-grid-tests-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory
        preferences.set(true, forKey: "macGridView")
        preferences.set(false, forKey: "phoneGridView")
        let model = LocalCopyModel(leftFolder: folder, rightFolder: folder, preferences: preferences)
        XCTAssertFalse(model.leftGrid)
        XCTAssertFalse(model.rightGrid)
        model.leftGrid = true
        let restored = LocalCopyModel(leftFolder: folder, rightFolder: folder, preferences: preferences)
        XCTAssertTrue(restored.leftGrid)
        XCTAssertFalse(restored.rightGrid)
        restored.leftGrid = false
        restored.rightGrid = true
        let again = LocalCopyModel(leftFolder: folder, rightFolder: folder, preferences: preferences)
        XCTAssertFalse(again.leftGrid)
        XCTAssertTrue(again.rightGrid)
        XCTAssertTrue(preferences.bool(forKey: "macGridView"))
        XCTAssertFalse(preferences.bool(forKey: "phoneGridView"))
    }

    @MainActor
    func testSwitchingLayoutsPreservesBothSelectionsAndFolders() throws {
        let suite = "PhoneBridge-grid-selection-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory
        let model = LocalCopyModel(leftFolder: folder, rightFolder: folder, preferences: preferences)
        model.leftFiles = [PhoneFile(path: "/test/left", isDirectory: false)]
        model.rightFiles = [PhoneFile(path: "/test/right", isDirectory: false)]
        model.leftSelection = ["/test/left"]
        model.rightSelection = ["/test/right"]
        model.leftGrid = true
        model.rightGrid = true
        model.leftGrid = false
        XCTAssertEqual(model.leftSelection, ["/test/left"])
        XCTAssertEqual(model.rightSelection, ["/test/right"])
        XCTAssertEqual(model.leftFolder, folder)
        XCTAssertEqual(model.rightFolder, folder)
        XCTAssertFalse(model.busy)
    }

    @MainActor
    func testGridCommandAndShiftSelectionKeepIndependentPaneAnchors() throws {
        let suite = "PhoneBridge-grid-ranges-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = LocalCopyModel(leftFolder: .temporaryDirectory, rightFolder: .temporaryDirectory, preferences: preferences)
        let files = ["a", "b", "c", "d"].map { PhoneFile(path: "/left/" + $0, isDirectory: false) }
        let rightFiles = ["one", "two"].map { PhoneFile(path: "/right/" + $0, isDirectory: false) }
        model.leftFiles = files
        model.rightFiles = rightFiles
        model.selectGridItem(files[1], left: true)
        model.selectGridItem(rightFiles[0], left: false)
        model.selectGridItem(files[3], left: true, extending: true)
        XCTAssertEqual(model.leftSelection, Set(files[1...3].map(\.path)))
        model.selectGridItem(files[0], left: true, extending: true)
        XCTAssertEqual(model.leftSelection, Set(files[0...1].map(\.path)))
        model.selectGridItem(files[3], left: true, extending: true, toggling: true)
        XCTAssertEqual(model.leftSelection, Set(files.map(\.path)))
        model.selectGridItem(files[1], left: true, toggling: true)
        XCTAssertEqual(model.leftSelection, [files[0].path, files[2].path, files[3].path])
        model.selectGridItem(rightFiles[1], left: false, extending: true)
        XCTAssertEqual(model.rightSelection, Set(rightFiles.map(\.path)))
        let before = model.leftSelection
        model.selectGridItem(PhoneFile(path: "/stale/item", isDirectory: false), left: true)
        XCTAssertEqual(model.leftSelection, before)
        model.busy = true
        model.selectGridItem(files[0], left: true, toggling: true)
        XCTAssertEqual(model.leftSelection, before)
    }

    @MainActor
    func testListSelectionBecomesGridRangeAnchor() throws {
        let suite = "PhoneBridge-list-grid-anchor-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = LocalCopyModel(leftFolder: .temporaryDirectory, rightFolder: .temporaryDirectory, preferences: preferences)
        let files = ["a", "b", "c", "d"].map { PhoneFile(path: "/left/" + $0, isDirectory: false) }
        model.leftFiles = files
        model.selectGridItem(files[0], left: true)
        model.leftGrid = false
        model.leftSelection = [files[2].path]
        model.leftGrid = true
        model.selectGridItem(files[3], left: true, extending: true)
        XCTAssertEqual(model.leftSelection, Set(files[2...3].map(\.path)))
    }

    @MainActor
    func testGridSelectionCopiesBothWaysAndKeepsSources() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneBridge-grid-copy-\(UUID().uuidString)")
        let left = root.appendingPathComponent("laptop"), right = root.appendingPathComponent("drive")
        let suite = "PhoneBridge-grid-copy-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root); preferences.removePersistentDomain(forName: suite) }
        for name in ["a", "b", "c"] { try Data(name.utf8).write(to: left.appendingPathComponent(name)) }
        try Data("return payload".utf8).write(to: right.appendingPathComponent("return.txt"))
        let model = LocalCopyModel(leftFolder: left, rightFolder: right, preferences: preferences)
        model.leftGrid = true; model.rightGrid = true
        model.selectGridItem(try XCTUnwrap(model.leftFiles.first), left: true)
        model.selectGridItem(try XCTUnwrap(model.leftFiles.last), left: true, extending: true)
        model.leftGrid = false; model.leftGrid = true
        XCTAssertEqual(model.leftSelection.count, 3)
        model.copySelected(fromLeft: true)
        for _ in 0..<1000 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.busy); XCTAssertNil(model.errorMessage); XCTAssertTrue(model.transferComplete)
        for name in ["a", "b", "c"] {
            XCTAssertEqual(try String(contentsOf: left.appendingPathComponent(name)), name)
            XCTAssertEqual(try String(contentsOf: right.appendingPathComponent(name)), name)
        }
        model.selectGridItem(try XCTUnwrap(model.rightFiles.first { $0.name == "return.txt" }), left: false)
        model.copySelected(fromLeft: false)
        for _ in 0..<1000 { if !model.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.busy); XCTAssertNil(model.errorMessage); XCTAssertTrue(model.transferComplete)
        XCTAssertEqual(try String(contentsOf: left.appendingPathComponent("return.txt")), "return payload")
        XCTAssertEqual(try String(contentsOf: right.appendingPathComponent("return.txt")), "return payload")
    }
}
