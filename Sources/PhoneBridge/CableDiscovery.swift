import Foundation
import Network
import Darwin

private let cableService = "_phonebridge-cable._tcp"
private let cableDiscoveryPort = NWEndpoint.Port(rawValue: 46877)!

enum CableLink {
    static func isDirect(_ address: String) -> Bool {
        let raw = address.split(separator: ".")
        let parts = raw.compactMap { UInt8($0) }
        return raw.count == 4 && parts.count == 4 && parts.map(String.init).joined(separator: ".") == address
            && parts[0] == 169 && parts[1] == 254
    }

    static func invitation(_ links: [String]) -> String? {
        links.first { link in
            guard let pair = try? WirelessPairing(link: link) else { return false }
            return isDirect(pair.host)
        }
    }

    static func fetch(_ host: String, port: UInt16) throws -> String {
        guard isDirect(host) else { throw BridgeError.message("Invalid direct cable address") }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeError.message("Could not open the cable connection") }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard host.withCString({ inet_pton(AF_INET, $0, &address.sin_addr) }) == 1 else {
            throw BridgeError.message("Invalid direct cable address")
        }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw BridgeError.message("Could not prepare the cable connection") }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connected != 0 {
            guard errno == EINPROGRESS else { throw BridgeError.message("Could not reach the other Mac over the cable") }
            var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard Darwin.poll(&event, 1, 5_000) > 0 else { throw BridgeError.message("Cable connection timed out") }
            var failure: Int32 = 0, length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length) == 0, failure == 0 else {
                throw BridgeError.message("Could not reach the other Mac over the cable")
            }
        }
        var received = Data()
        while received.count < 1024 {
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard Darwin.poll(&event, 1, 5_000) > 0 else { throw BridgeError.message("The other Mac did not answer") }
            var bytes = [UInt8](repeating: 0, count: 1024 - received.count)
            let count = Darwin.recv(fd, &bytes, bytes.count, 0)
            guard count > 0 else { throw BridgeError.message("The cable connection closed early") }
            received.append(contentsOf: bytes.prefix(count))
            if received.contains(10) { break }
        }
        guard let line = String(data: received, encoding: .utf8)?.split(separator: "\n", maxSplits: 1).first else {
            throw BridgeError.message("Invalid response from the other Mac")
        }
        let link = String(line)
        guard let pair = try? WirelessPairing(link: link), pair.host == host else {
            throw BridgeError.message("The other Mac returned a different cable address")
        }
        return link
    }
}

/// Published only while the user has deliberately shared a folder. Requests from
/// Wi-Fi addresses are rejected; the invitation is available to the direct cable peer.
final class CableShareAnnouncer {
    private let queue = DispatchQueue(label: "PhoneBridge.cable-share")
    private var listener: NWListener?
    private let invitation: String

    init?(links: [String], port: NWEndpoint.Port = cableDiscoveryPort) {
        guard let invitation = CableLink.invitation(links) else { return nil }
        self.invitation = invitation
        do {
            let listener = try NWListener(using: .tcp, on: port)
            guard let host = try? WirelessPairing(link: invitation).host else { return nil }
            let record = NWTXTRecord(["host": host, "port": String(port.rawValue)])
            listener.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: cableService, txtRecord: record)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
            self.listener = listener
        } catch { return nil }
    }

    private func accept(_ connection: NWConnection) {
        guard case let .hostPort(host, _) = connection.endpoint,
              CableLink.isDirect(String(describing: host)) else { connection.cancel(); return }
        connection.start(queue: queue)
        let data = Data((invitation + "\n").utf8)
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() { listener?.cancel(); listener = nil }
    deinit { stop() }
}

@MainActor final class CableDiscoveryModel: ObservableObject {
    @Published var nearby: [NWBrowser.Result] = []
    @Published var message = "Looking for a Mac sharing over the cable…"
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "PhoneBridge.cable-find")
    private var generation = UUID()

    func start() {
        stop()
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.wifi]
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: cableService, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.nearby = Array(results)
                self?.message = results.isEmpty ? "No cable Mac is sharing yet. On the other Mac, choose a folder to share." : "Select the Mac you want to connect to."
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                Task { @MainActor [weak self] in self?.message = "Could not search the cable: \(error.localizedDescription)" }
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    func connect(_ result: NWBrowser.Result, paired: @escaping (String) -> Void) {
        message = "Connecting to the other Mac…"
        guard case let .bonjour(record) = result.metadata,
              case let .string(host)? = record.getEntry(for: "host"), CableLink.isDirect(host),
              case let .string(portText)? = record.getEntry(for: "port"),
              let portNumber = UInt16(portText), portNumber > 0 else {
            message = "The nearby Mac did not provide a usable cable address. Restart sharing there and try again."
            return
        }
        let attempt = UUID(); generation = attempt
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let answer = Result { try CableLink.fetch(host, port: portNumber) }
            Task { @MainActor [weak self] in
                guard let self, self.generation == attempt else { return }
                switch answer {
                case .success(let value): paired(value)
                case .failure(let error): self.message = error.localizedDescription
                }
            }
        }
    }

    func stop() { generation = UUID(); browser?.cancel(); browser = nil; nearby = [] }
    deinit { browser?.cancel() }
}

extension NWEndpoint {
    var cableDisplayName: String {
        if case let .service(name, _, _, _) = self { return name }
        return String(describing: self)
    }
}
