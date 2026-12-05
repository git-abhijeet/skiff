import XCTest
import AppKit
@testable import Skiff

private final class PairingResult: @unchecked Sendable {
    private let lock = NSLock()
    private var storedLink = ""
    private var storedName = ""
    func set(_ link: String, _ name: String) { lock.lock(); storedLink = link; storedName = name; lock.unlock() }
    var value: (String, String) { lock.lock(); defer { lock.unlock() }; return (storedLink, storedName) }
}
final class LaptopPairingTests: XCTestCase {
    func testLaptopInvitationRejectsNonlocalAndInvalidSecrets() throws {
        let link = "skiff://connect?hosts=192.168.43.2,10.0.0.3&port=43210&key=\(String(repeating: "a", count: 64))&id=\(String(repeating: "b", count: 32))&name=My%20Mac"
        let invitation = try LaptopInvitation(link: link)
        XCTAssertEqual(invitation.hosts, ["192.168.43.2", "10.0.0.3"])
        XCTAssertEqual(invitation.name, "My Mac"); XCTAssertEqual(invitation.key.count, 32)
        for bad in [link.replacingOccurrences(of: "192.168.43.2", with: "8.8.8.8"), link.replacingOccurrences(of: "port=43210", with: "port=0"), link.replacingOccurrences(of: "key=" + String(repeating: "a", count: 64), with: "key=short"), link.replacingOccurrences(of: "id=" + String(repeating: "b", count: 32), with: "id=short"), "https://example.com"] { XCTAssertThrowsError(try LaptopInvitation(link: bad)) }
    }
    func testPhoneScansLaptopInvitationAndEncryptedOfferConnects() async throws {
        guard let java = ProcessInfo.processInfo.environment["SKIFF_TEST_JAVA"] else { throw XCTSkip("Opt in to the disposable Android-server pairing fixture.") }
        guard let tools = ProcessInfo.processInfo.environment["SKIFF_ANDROID_TOOLS"], !tools.isEmpty else { throw XCTSkip("Set SKIFF_ANDROID_TOOLS to the verified Android tools directory to run the pairing fixture.") }
        let toolsDirectory = URL(fileURLWithPath: tools)
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let qrFile = root.appendingPathComponent("laptop-qr.png")
        let ready = expectation(description: "Laptop QR ready")
        let offered = expectation(description: "Authenticated phone offer received"); offered.assertForOverFulfill = true
        let result = PairingResult()
        let receiver = try LaptopPairingReceiver(hosts: ["127.0.0.1"], ready: { link in
            do {
                let image = try XCTUnwrap(laptopQRCode(link)); let data = try XCTUnwrap(image.tiffRepresentation)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data)); let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:])); try png.write(to: qrFile)
            } catch { XCTFail("Cannot write disposable QR") }; ready.fulfill()
        }, offered: { link, name in result.set(link, name); offered.fulfill() }, failed: { _ in XCTFail("Laptop listener failed") })
        defer { receiver.stop() }
        await fulfillment(of: [ready], timeout: 5)
        let server = Process(); server.executableURL = URL(fileURLWithPath: java)
        server.arguments = ["-cp", [project.appendingPathComponent("Android/build/server-tests").path, toolsDirectory.appendingPathComponent("json.jar").path, toolsDirectory.appendingPathComponent("zxing.jar").path].joined(separator: ":"), "local.personal.skiff.FixtureServer", project.appendingPathComponent("Android/build/fixture.p12").path, root.path, qrFile.path]
        let stderr = Pipe(); server.standardOutput = Pipe(); server.standardError = stderr; try server.run()
        defer { stopTestProcess(server) }
        await fulfillment(of: [offered], timeout: 15)
        XCTAssertEqual(result.value.1, "Fixture Android")
        let pairing = try WirelessPairing(link: result.value.0)
        let client = WirelessClient(pairing); defer { client.close() }
        let info = try await Task.detached { try client.info() }.value
        XCTAssertEqual(info.name, "Fixture Android")
        for _ in 0..<100 { if FileManager.default.fileExists(atPath: root.appendingPathComponent("reverse-ack.txt").path) { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("reverse-ack.txt")), "encrypted acknowledgement verified")
        let fixture = root.appendingPathComponent("internal/pairing-test.txt")
        try Data("laptop QR connected".utf8).write(to: fixture)
        let copied = try await Task.detached { try client.request("file", path: "/sdcard/pairing-test.txt") }.value
        XCTAssertEqual(String(data: copied, encoding: .utf8), "laptop QR connected")
    }
}
