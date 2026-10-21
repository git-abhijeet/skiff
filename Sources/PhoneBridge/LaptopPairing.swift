import Foundation
import Network
import CryptoKit
import SwiftUI
import CoreImage.CIFilterBuiltins
import Darwin

struct LaptopInvitation {
    let hosts: [String]
    let port: Int
    let key: Data
    let id: String
    let name: String
    init(link: String) throws {
        guard let parts = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), parts.scheme == "phonebridge", parts.host == "connect" else { throw BridgeError.message("Scan the QR displayed in PhoneBridge on your Mac.") }
        func value(_ name: String) -> String { parts.queryItems?.first(where: { $0.name == name })?.value ?? "" }
        hosts = value("hosts").split(separator: ",").map(String.init); port = Int(value("port")) ?? 0
        id = value("id"); name = String(value("name").prefix(80))
        let hex = value("key")
        guard !hosts.isEmpty, hosts.count <= 8, hosts.allSatisfy(Self.localIPv4), (1024...65535).contains(port), hex.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil, id.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil else { throw BridgeError.message("Invalid laptop QR. Generate a new one on your Mac.") }
        key = Data(stride(from: 0, to: 64, by: 2).map { offset in UInt8(String(Array(hex)[offset..<offset+2]), radix: 16)! })
    }
    static func localIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".").compactMap { Int($0) }
        return octets.count == 4 && octets.map(String.init).joined(separator: ".") == host && octets.allSatisfy { (0...255).contains($0) } && (octets[0] == 10 || octets[0] == 127 || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 169 && octets[1] == 254))
    }
    static func addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var result: [String] = []; var cursor = first
        while let item = cursor {
            defer { cursor = item.pointee.ifa_next }
            guard item.pointee.ifa_flags & UInt32(IFF_UP) != 0, let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let host = String(cString: buffer)
                if localIPv4(host), !host.hasPrefix("127."), !result.contains(host) { result.append(host) }
            }
        }
        return Array(result.prefix(8))
    }
}

// Only a QR holder can encrypt a valid offer or read its acknowledgement.
// File transfers continue to use the phone's pinned TLS certificate.
final class LaptopPairingReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "PhoneBridge.laptop-pairing")
    private let key = SymmetricKey(size: .bits256)
    private let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var stopped = false
    private var claimed = false
    private let hosts: [String]
    private let ready: @Sendable (String) -> Void
    private let offered: @Sendable (String, String) -> Void
    private let failed: @Sendable (String) -> Void
    init(hosts: [String] = LaptopInvitation.addresses(), ready: @escaping @Sendable (String) -> Void, offered: @escaping @Sendable (String, String) -> Void, failed: @escaping @Sendable (String) -> Void) throws {
        guard !hosts.isEmpty, hosts.allSatisfy(LaptopInvitation.localIPv4) else { throw BridgeError.message("Connect your Mac to Wi-Fi or your phone’s hotspot, then try again.") }
        self.hosts = hosts; self.ready = ready; self.offered = offered; self.failed = failed
        let listener = try NWListener(using: .tcp, on: .any); self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, !self.stopped else { return }
            if case .ready = state, let port = listener?.port {
                var parts = URLComponents(); parts.scheme = "phonebridge"; parts.host = "connect"
                let hex = self.key.withUnsafeBytes { Data($0).map { String(format: "%02x", $0) }.joined() }
                parts.queryItems = [URLQueryItem(name: "hosts", value: self.hosts.joined(separator: ",")), URLQueryItem(name: "port", value: String(port.rawValue)), URLQueryItem(name: "key", value: hex), URLQueryItem(name: "id", value: self.id), URLQueryItem(name: "name", value: Host.current().localizedName ?? "My Mac")]
                self.ready(parts.string!)
            }
            if case .failed = state { self.failed("Could not show pairing QR. Check local-network permission and try again."); self.stopOnQueue() }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 300) { [weak self] in
            guard let self, !self.stopped, !self.claimed else { return }
            self.failed("This QR expired. Click New QR to try again."); self.stopOnQueue()
        }
    }
    func stop() { queue.async { self.stopOnQueue() } }
    private func stopOnQueue() { stopped = true; listener?.cancel(); listener = nil; connections.values.forEach { $0.cancel() }; connections.removeAll() }
    private func finish(_ connection: NWConnection) { connections.removeValue(forKey: ObjectIdentifier(connection)); connection.cancel() }
    private func accept(_ connection: NWConnection) {
        guard !stopped, !claimed, connections.count < 4, case let .hostPort(host, _) = connection.endpoint, LaptopInvitation.localIPv4(String(describing: host)) else { connection.cancel(); return }
        connections[ObjectIdentifier(connection)] = connection; connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in if let self, let connection { self.finish(connection) } }
        receive(connection, buffer: Data())
    }
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8196 - buffer.count) { [weak self] data, _, complete, error in
            guard let self, !self.stopped, !self.claimed else { connection.cancel(); return }
            var bytes = buffer; if let data { bytes.append(data) }
            if bytes.count >= 4 {
                let length = bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                guard length >= 28, length <= 8192, bytes.count <= length + 4 else { self.finish(connection); return }
                if bytes.count == length + 4 { self.decode(connection, payload: Data(bytes.dropFirst(4))); return }
            }
            guard error == nil, !complete, bytes.count < 8196 else { self.finish(connection); return }
            self.receive(connection, buffer: bytes)
        }
    }
    private func decode(_ connection: NWConnection, payload: Data) {
        do {
            let box = try AES.GCM.SealedBox(combined: payload)
            let data = try AES.GCM.open(box, using: key, authenticating: Data(id.utf8))
            struct Offer: Decodable { let link: String; let name: String }
            let offer = try JSONDecoder().decode(Offer.self, from: data)
            let pairing = try WirelessPairing(link: offer.link)
            guard case let .hostPort(host, _) = connection.endpoint, pairing.host == String(describing: host) else { throw BridgeError.message("Phone address does not match its connection.") }
            claimed = true; listener?.cancel(); listener = nil
            let reply = try AES.GCM.seal(Data("{\"accepted\":true}".utf8), using: key, authenticating: Data(id.utf8)).combined!
            var frame = Data(); let length = UInt32(reply.count).bigEndian
            withUnsafeBytes(of: length) { frame.append(contentsOf: $0) }; frame.append(reply)
            connection.send(content: frame, completion: .contentProcessed { [weak self] _ in self?.finish(connection) })
            for other in Array(connections.values) where other !== connection { finish(other) }
            offered(offer.link, String(offer.name.prefix(80)))
        } catch { finish(connection) }
    }
}

func laptopQRCode(_ link: String) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator(); filter.message = Data(link.utf8); filter.correctionLevel = "M"
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)), let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: 300, height: 300))
}

@MainActor final class LaptopPairingModel: ObservableObject {
    @Published var image: NSImage?
    @Published var message = "Preparing your QR…"
    @Published var pendingLink: String?
    @Published var phoneName = ""
    private var receiver: LaptopPairingReceiver?
    private var attempt = UUID()
    func start() {
        stop(); let generation = attempt; image = nil; pendingLink = nil; phoneName = ""; message = "Preparing your QR…"
        do {
            receiver = try LaptopPairingReceiver(ready: { [weak self] link in
                DispatchQueue.main.async {
                    guard let self, self.attempt == generation else { return }
                    self.image = laptopQRCode(link)
                    self.message = self.image == nil ? "Could not generate QR. Click New QR to try again." : "On your phone, tap Scan laptop QR and point its camera here."
                }
            }, offered: { [weak self] link, name in
                DispatchQueue.main.async { guard let self, self.attempt == generation else { return }; self.pendingLink = link; self.phoneName = name; self.image = nil; self.message = "\(name) is ready. Click Connect phone to finish pairing." }
            }, failed: { [weak self] message in
                DispatchQueue.main.async { guard let self, self.attempt == generation else { return }; self.image = nil; self.message = message }
            })
        } catch { message = error.localizedDescription }
    }
    func stop() { attempt = UUID(); receiver?.stop(); receiver = nil }
}

struct LaptopPairingView: View {
    @StateObject private var pairing = LaptopPairingModel()
    @Environment(\.dismiss) private var dismiss
    let pair: (String) -> Void
    let useUSB: () -> Void
    @State private var manualLink = ""
    var body: some View {
        VStack(spacing: 14) {
            Text("Connect your phone").font(.title.bold())
            Text("Join the same Wi-Fi on both devices, or connect your Mac to your phone’s hotspot.").multilineTextAlignment(.center)
            if let image = pairing.image { Image(nsImage: image).interpolation(.none).resizable().frame(width: 300, height: 300).padding(12).background(.white) }
            else { Image(systemName: pairing.pendingLink == nil ? "wifi" : "iphone.gen3.radiowaves.left.and.right").font(.system(size: 64)).frame(height: 150).foregroundStyle(.blue) }
            Text(pairing.message).multilineTextAlignment(.center)
            Text("Open PhoneBridge on Android, allow file access, then tap Scan laptop QR. Keep the phone app open while copying.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let link = pairing.pendingLink { Button("Connect phone") { pairing.stop(); dismiss(); pair(link) }.buttonStyle(.borderedProminent) }
            DisclosureGroup("Use an older Android companion") {
                SecureField("Paste the phone’s pairing link", text: $manualLink).textFieldStyle(.roundedBorder)
                Button("Pair using link") { pairing.stop(); dismiss(); pair(manualLink) }.disabled(manualLink.isEmpty)
            }.font(.caption)
            HStack {
                Button("Get Android app") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.resourceURL!.appendingPathComponent("PhoneBridge-Android.apk")]) }
                Button("New QR") { pairing.start() }
                Spacer()
                Button("Use USB") { pairing.stop(); dismiss(); useUSB() }
                Button("Cancel") { pairing.stop(); dismiss() }
            }
        }.padding(28).frame(width: 570).onAppear { pairing.start() }.onDisappear { pairing.stop() }
    }
}
