import XCTest
import SwiftUI
import AppKit
import ScreenCaptureKit
@testable import PhoneBridge

final class LocalCopyUITests: XCTestCase {
    @MainActor
    func testNativeLocalCopyViewSnapshots() async throws {
        guard let path = ProcessInfo.processInfo.environment["PHONEBRIDGE_LOCAL_UI_EVIDENCE"] else {
            throw XCTSkip("Opt in with a native UI snapshot output directory.")
        }
        guard CGPreflightScreenCaptureAccess() else {
            throw XCTSkip("Screen capture permission is required for complete native SwiftUI window snapshots.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneBridge-ui-\(UUID().uuidString)")
        let left = root.appendingPathComponent("Laptop test folder"), right = root.appendingPathComponent("USB test folder")
        try FileManager.default.createDirectory(at: left.appendingPathComponent("Sample photos"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: false)
        try Data("test".utf8).write(to: left.appendingPathComponent("A long file name - caf\u{00e9} \u{7167}\u{7247} sample.txt"))
        defer { try? FileManager.default.removeItem(at: root) }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "PhoneBridge-ui-layout-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = LocalCopyModel(leftFolder: left, rightFolder: right, preferences: preferences)
        let inventory = try PropertyListSerialization.data(fromPropertyList: ["WholeDisks": [], "AllDisksAndPartitions": []], format: .xml, options: 0)
        let formatter = VolumeFormatModel(service: VolumeFormatService(execute: { args in
            guard args == ["list", "-plist", "external", "physical"] else { throw BridgeError.message("No erase commands are allowed in UI snapshots") }
            return inventory
        }))
        let workspace = WorkspaceModel(local: model, formatter: formatter, preferences: preferences, readUSB: { "List of devices attached\nUI device model:Fixture_Phone\n" })
        let states: [(String, NSSize)] = [
            ("idle-min", NSSize(width: 920, height: 660)),
            ("idle-wide", NSSize(width: 1280, height: 800)),
            ("grid-min", NSSize(width: 920, height: 660)),
            ("grid-wide", NSSize(width: 1280, height: 800)),
            ("mixed-left-grid", NSSize(width: 920, height: 660)),
            ("mixed-right-grid", NSSize(width: 920, height: 660)),
            ("unified-local", NSSize(width: 920, height: 700)),
            ("unified-phone", NSSize(width: 920, height: 700)),
            ("unified-phone-left", NSSize(width: 1280, height: 800)),
            ("copying", NSSize(width: 920, height: 660)),
            ("complete", NSSize(width: 920, height: 660)),
            ("unavailable", NSSize(width: 920, height: 660))
        ]
        for (state, size) in states {
            model.leftGrid = state.hasPrefix("grid") || state == "mixed-left-grid"
            model.rightGrid = state.hasPrefix("grid") || state == "mixed-right-grid"
            model.busy = state == "copying"
            model.transferComplete = state == "complete"
            model.progress = state == "copying" ? 0.42 : state == "complete" ? 1 : nil
            model.status = state == "copying" ? "Copying: Sample photos" : state == "complete" ? "Copy complete - SHA-256 verified. Originals were kept." : "Choose a folder on each side, select files, then copy across. Originals stay where they are."
            workspace.left = .mac; workspace.right = .mac
            if state == "unified-phone" || state == "unified-phone-left" {
                workspace.phone.serial = "UI"
                workspace.phone.files = [PhoneFile(path: "/sdcard/Fixture photo.jpg", isDirectory: false)]
                let endpoint = WorkspaceEndpoint.phone(WorkspacePhone(id: "UI", name: "Fixture phone", network: false))
                if state == "unified-phone-left" { workspace.left = endpoint } else { workspace.right = endpoint }
            }
            let host = NSHostingView(rootView: Group {
                if state.hasPrefix("unified") { UnifiedWorkspaceView(model: workspace) }
                else { LocalCopyView(model: model) }
            })
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            window.orderFront(nil)
            try await Task.sleep(nanoseconds: 300_000_000)
            if state == "unavailable" { model.rightError = "Drive disconnected. Reconnect it or choose another folder." }
            try await Task.sleep(nanoseconds: 100_000_000)
            host.layoutSubtreeIfNeeded()
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let ownWindow = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
            let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
            let configuration = SCStreamConfiguration()
            configuration.width = Int(size.width)
            configuration.height = Int(size.height)
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(state + ".png"))
            XCTAssertGreaterThan(png.count, 5000)
        }
    }
}
