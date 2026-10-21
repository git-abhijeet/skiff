import XCTest
import Network
@testable import PhoneBridge

final class ComputerTests: XCTestCase {
    func testCableDiscoveryPublishesOnlyLinkLocalInvitation() throws {
        let token = String(repeating: "a", count: 64), pin = String(repeating: "b", count: 64)
        let wifi = "phonebridge://pair?host=192.168.20.49&port=45678&token=\(token)&pin=\(pin)"
        let cable = "phonebridge://pair?host=169.254.21.203&port=45678&token=\(token)&pin=\(pin)"
        XCTAssertEqual(CableLink.invitation([wifi, cable]), cable)
        XCTAssertNil(CableLink.invitation([wifi]))
        XCTAssertFalse(CableLink.isDirect("169.253.21.203"))
        XCTAssertFalse(CableLink.isDirect("169.254.21.203.example.com"))
    }
    @MainActor func testCableDiscoveryConnectsWithoutPastingLink() async throws {
        guard let host = LaptopInvitation.addresses().first(where: CableLink.isDirect) else {
            throw XCTSkip("No direct cable network is connected.")
        }
        let link = "phonebridge://pair?host=\(host)&port=45678&token=\(String(repeating: "c", count: 64))&pin=\(String(repeating: "d", count: 64))"
        guard let share = CableShareAnnouncer(links: [link], port: NWEndpoint.Port(rawValue: 46878)!) else { throw XCTSkip("Cable discovery port is unavailable.") }
        defer { share.stop() }
        let finder = CableDiscoveryModel(); finder.start()
        defer { finder.stop() }
        var result: NWBrowser.Result?
        for _ in 0..<40 {
            result = finder.nearby.first { entry in
                guard case let .bonjour(record) = entry.metadata,
                      case let .string(value)? = record.getEntry(for: "port") else { return false }
                return value == "46878"
            }
            if result != nil { break }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        let found = try XCTUnwrap(result, "The direct cable share should be discoverable")
        let connected = expectation(description: "Receive direct cable invitation")
        finder.connect(found) { value in XCTAssertEqual(value, link); connected.fulfill() }
        await fulfillment(of: [connected], timeout: 5)
    }
    func testDirectLinkLocalPairingAndComputerMetadata() throws {
        let pairing = try WirelessPairing(link: "phonebridge://pair?host=169.254.12.34&port=45678&token=\(String(repeating: "a", count: 64))&pin=\(String(repeating: "b", count: 64))")
        XCTAssertEqual(pairing.host, "169.254.12.34")
        let info = try JSONDecoder().decode(WirelessInfo.self, from: Data(#"{"name":"Windows laptop","platform":"windows","storages":[{"path":"/sdcard","name":"Shared folder"}],"capabilities":["sha256","resume-upload"]}"#.utf8))
        XCTAssertEqual(info.platform, "windows")
        XCTAssertEqual(info.storages.first?.name, "Shared folder")
        XCTAssertTrue(info.allowsWrite, "Legacy peers without permission metadata retain compatibility")
        XCTAssertTrue(info.allowsDelete)
        let restricted = try JSONDecoder().decode(WirelessInfo.self, from: Data(#"{"name":"Shared Mac","platform":"mac","storages":[{"path":"/sdcard","name":"Shared folder"}],"capabilities":[],"permissions":["read","write"]}"#.utf8))
        XCTAssertTrue(restricted.allowsWrite)
        XCTAssertFalse(restricted.allowsDelete)
    }
    func testSwiftClientConnectsToDesktopAndVerifiedHelperCopies() async throws {
        guard let java = ProcessInfo.processInfo.environment["PHONEBRIDGE_PEER_JAVA"], let jar = ProcessInfo.processInfo.environment["PHONEBRIDGE_PEER_JAR"] else { throw XCTSkip("Opt in with the bundled peer runtime and disposable desktop server.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shared = root.appendingPathComponent("shared"), downloads = root.appendingPathComponent("downloads")
        try FileManager.default.createDirectory(at: shared.appendingPathComponent("photos/empty"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let data = Data(repeating: 42, count: 512_000)
        try data.write(to: shared.appendingPathComponent("photos/photo.jpg"))
        let server = Process(), input = Pipe(), output = Pipe(); server.executableURL = URL(fileURLWithPath: java)
        server.arguments = ["-jar", jar, "serve", shared.path, root.appendingPathComponent("identity").path, "test-loopback"]
        server.standardInput = input; server.standardOutput = output; server.standardError = Pipe(); try server.run()
        defer { stopTestProcess(server, input: input); try? FileManager.default.removeItem(at: root) }
        let ready = await Task.detached { output.fileHandleForReading.availableData }.value
        let value = try XCTUnwrap(try JSONSerialization.jsonObject(with: ready) as? [String: Any])
        let link = try XCTUnwrap((value["links"] as? [String])?.first), pairing = try WirelessPairing(link: link)
        let client = WirelessClient(pairing); defer { client.close() }
        let info = try await Task.detached { try client.info() }.value
        XCTAssertEqual(info.platform, "mac")
        XCTAssertTrue(info.allowsWrite)
        XCTAssertFalse(info.allowsDelete, "Desktop sharing must default to deletion disabled")
        let runner = CommandRunner()
        let result = try await Task.detached { try runner.run(pairing.executable, ["pull", "-a", "/sdcard/photos", downloads.path]) }.value
        XCTAssertTrue(result.contains("Verified copy complete"))
        XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent("photos/photo.jpg")), data)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("photos/empty").path))
        let upload = root.appendingPathComponent("from Mac.txt"); try Data("from native Mac".utf8).write(to: upload)
        _ = try await Task.detached { try runner.run(pairing.executable, ["push", upload.path, "/sdcard/"]) }.value
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("from Mac.txt")), "from native Mac")
        _ = try await Task.detached { try runner.run(pairing.executable, ["shell", "mkdir -- '/sdcard/New folder'"]) }.value
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.appendingPathComponent("New folder").path))
    }
}
