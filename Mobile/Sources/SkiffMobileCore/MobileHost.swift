import Foundation
import Network
import CryptoKit
import Darwin

/// Shares one folder from this iPhone using the same pinned-TLS protocol as Android and computer hosts,
/// so iPhones, Android phones, Macs and Windows PCs can all browse it, send to it and resume transfers.
///
/// The folder appears to peers as `/sdcard`, the virtual root every Skiff host uses.
/// Uploads are staged in hidden `.skiff-transfer-` files, verified by size and SHA-256, and published
/// without overwriting anything. Paths are confined to the shared folder; symbolic links are refused.
public final class MobileHost: @unchecked Sendable {
    public struct Permissions: Sendable, Equatable {
        public var read: Bool, write: Bool, delete: Bool
        public init(read: Bool = true, write: Bool = true, delete: Bool = false) { self.read = read; self.write = write; self.delete = delete }
        var names: [String] { (read ? ["read"] : []) + (write ? ["write"] : []) + (delete ? ["delete"] : []) }

        func authorize(_ endpoint: String, _ method: String) throws {
            if endpoint == "/v1/info" { return }
            let mutation = (endpoint == "/v1/mkdir" && method == "POST") || (endpoint == "/v1/upload-status" && method == "GET") || (endpoint == "/v1/file" && method == "PUT")
            let removal = endpoint == "/v1/delete" && method == "POST"
            if removal && !delete { throw HostError.rejected("This share does not allow permanent deletion") }
            if mutation && !write { throw HostError.rejected("This share is read only") }
            if !mutation && !removal && !read { throw HostError.rejected("This share does not allow browsing") }
        }
    }

    public let token: String
    public let pin: String
    public let name: String
    public let permissions: Permissions
    public var port: Int { Int(listener.port?.rawValue ?? 0) }
    let root: URL
    private let listener: NWListener
    private let queue = DispatchQueue(label: "local.personal.skiff.host")
    private let lock = NSLock()
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var activeUploads: Set<String> = []
    private var stopped = false
    private let changed: @Sendable () -> Void

    private init(root: URL, identity: HostIdentity, name: String, permissions: Permissions, changed: @escaping @Sendable () -> Void) throws {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.name = name; self.permissions = permissions; self.changed = changed
        pin = identity.pin
        var secret = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, secret.count, &secret) == errSecSuccess else { throw HostError.rejected("No secure randomness available.") }
        token = secret.map { String(format: "%02x", $0) }.joined()
        let tls = NWProtocolTLS.Options()
        guard let local = sec_identity_create(identity.identity) else { throw HostError.rejected("This iPhone's sharing certificate is unusable.") }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, local)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.includePeerToPeer = false
        listener = try NWListener(using: parameters, on: .any)
    }

    /// Starts sharing `root` and returns once the listener has a port.
    public static func start(sharing root: URL, identity: HostIdentity, name: String, permissions: Permissions = Permissions(),
                             changed: @escaping @Sendable () -> Void = {}) async throws -> MobileHost {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw HostError.rejected("Choose a folder to share.") }
        let host = try MobileHost(root: root, identity: identity, name: name, permissions: permissions, changed: changed)
        try await host.begin()
        return host
    }

    private func begin() async throws {
        let ready = Once()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: if ready.claim() { continuation.resume() }
                case .failed(let error):
                    if ready.claim() { continuation.resume(throwing: error) } else { self?.stop() }
                case .cancelled: if ready.claim() { continuation.resume(throwing: HostError.closed) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    public func invitation(host: String) -> String { "skiff://pair?host=\(host)&port=\(port)&token=\(token)&pin=\(pin)" }

    public func stop() {
        lock.lock(); stopped = true; let open = Array(connections.values); connections.removeAll(); lock.unlock()
        listener.cancel()
        for connection in open { connection.cancel() }
    }

    deinit { listener.cancel() }

    /// Private IPv4 addresses peers can reach, Wi-Fi first, then the personal hotspot.
    public static func localAddresses() -> [String] {
        var found: [(rank: Int, address: String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(item.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host), interface = String(cString: item.pointee.ifa_name)
            guard (try? PeerInvitation(link: "skiff://pair?host=\(text)&port=1024&token=\(String(repeating: "0", count: 64))&pin=\(String(repeating: "0", count: 64))")) != nil else { continue }
            let rank = interface == "en0" ? 0 : interface.hasPrefix("bridge") ? 1 : interface.hasPrefix("en") ? 2 : 3
            if !found.contains(where: { $0.address == text }) { found.append((rank, text)) }
        }
        return found.sorted { $0.rank < $1.rank }.map(\.address)
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        lock.lock()
        guard !stopped, connections.count < 16 else { lock.unlock(); connection.cancel(); return }
        connections[id] = connection
        lock.unlock()
        connection.start(queue: queue)
        let channel = Channel(connection: connection, queue: queue)
        Task {
            await self.serve(channel)
            connection.cancel()
            self.lock.lock(); self.connections[id] = nil; self.lock.unlock()
        }
    }

    private func serve(_ channel: Channel) async {
        // Reuse one TLS session for a folder, but bound idle time and request count, like other hosts.
        for index in 0..<128 {
            guard let first = try? await channel.line(timeout: index == 0 ? 120 : 3) else { return }
            guard await handle(first, channel) else { return }
        }
    }

    private func handle(_ first: String, _ channel: Channel) async -> Bool {
        var responseStarted = false
        do {
            let parts = first.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[2] == "HTTP/1.1" else { throw HostError.rejected("Invalid request") }
            let method = parts[0]
            var headers: [String: String] = [:]
            for index in 0..<64 {
                let row = try await channel.line(timeout: 120)
                if row.isEmpty { break }
                guard let colon = row.firstIndex(of: ":"), colon != row.startIndex else { throw HostError.rejected("Invalid header") }
                let key = row[..<colon].lowercased()
                guard headers[key] == nil else { throw HostError.rejected("Duplicate header") }
                headers[key] = row[row.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if index == 63 { throw HostError.rejected("Too many headers") }
            }
            let keepOpen = headers["connection"]?.lowercased() != "close"
            if headers["transfer-encoding"] != nil { throw HostError.rejected("Chunked requests unsupported") }
            if method != "PUT", Int64(headers["content-length"] ?? "0") != 0 { throw HostError.rejected("Unexpected request body") }
            guard Self.constantTimeEqual(headers["authorization"] ?? "", "Bearer " + token) else {
                try await channel.reply(401, text: "Pair again using the iPhone QR.")
                return false
            }
            let (endpoint, path) = Self.parse(parts[1])
            try permissions.authorize(endpoint, method)
            if endpoint == "/v1/info" && method == "GET" {
                try await channel.reply(200, json: [
                    "name": name, "platform": "ios", "capabilities": ["sha256", "range", "resume-upload"],
                    "permissions": permissions.names, "storages": [["path": "/sdcard", "name": "iPhone files"]]
                ])
                return keepOpen
            }
            let (file, virtual) = try resolve(path)
            switch (endpoint, method) {
            case ("/v1/hash", "GET"):
                let (size, hash) = try Self.hash(file)
                try await channel.reply(200, json: ["size": size, "sha256": hash])
            case ("/v1/exists", "GET"):
                try await channel.reply(200, text: Self.status(file) == nil ? "ABSENT" : "EXISTS")
            case ("/v1/list", "GET"):
                guard Self.status(file)?.directory == true else { throw HostError.rejected("Cannot read this folder") }
                var rows: [[String: Any]] = []
                for child in try FileManager.default.contentsOfDirectory(atPath: file.path) where !child.hasPrefix(".skiff-") {
                    guard let info = Self.status(file.appendingPathComponent(child)), !info.link else { continue }
                    rows.append(info.json(virtual + "/" + child))
                }
                try await channel.reply(200, jsonArray: rows)
            case ("/v1/tree", "GET"):
                var rows: [[String: Any]] = []
                try tree(file, virtual, depth: 0, into: &rows)
                try await channel.reply(200, jsonArray: rows)
            case ("/v1/file", "GET"):
                guard let info = Self.status(file), info.file else { throw HostError.rejected("File unavailable") }
                var offset: Int64 = 0
                if let range = headers["range"] {
                    guard range.hasPrefix("bytes="), range.hasSuffix("-"), let value = Int64(range.dropFirst(6).dropLast()), value >= 0 else { throw HostError.rejected("Invalid range") }
                    guard value <= info.size else { throw HostError.rejected("Range outside file") }
                    offset = value
                }
                let input = try FileHandle(forReadingFrom: file)
                defer { try? input.close() }
                try input.seek(toOffset: UInt64(offset))
                var remaining = info.size - offset
                responseStarted = true
                try await channel.send(Channel.head(200, type: "application/octet-stream", length: remaining))
                while remaining > 0 {
                    guard let bytes = try input.read(upToCount: Int(min(remaining, 256 * 1024))), !bytes.isEmpty else { throw HostError.closed }
                    try await channel.send(bytes)
                    remaining -= Int64(bytes.count)
                }
            case ("/v1/mkdir", "POST"):
                guard Self.status(file) == nil, mkdir(file.path, 0o755) == 0 else { throw HostError.rejected("Folder exists or cannot be created") }
                changed()
                try await channel.reply(200, text: "")
            case ("/v1/upload-status", "GET"):
                let upload = try stage(file, virtual: virtual, headers: headers)
                try await channel.reply(200, json: ["offset": Self.status(upload.partial)?.size ?? 0])
            case ("/v1/file", "PUT"):
                try await receive(file, virtual: virtual, headers: headers, channel: channel)
                changed()
                try await channel.reply(200, text: "")
            case ("/v1/delete", "POST"):
                guard file != root else { throw HostError.rejected("Cannot delete the shared folder") }
                guard Self.status(file) != nil else { throw HostError.rejected("File unavailable") }
                try FileManager.default.removeItem(at: file)
                changed()
                try await channel.reply(200, text: "")
            default:
                throw HostError.rejected("Unsupported request")
            }
            return keepOpen
        } catch {
            // Never reuse a connection after an error: an unread upload body could remain.
            if !responseStarted { try? await channel.reply(400, text: (error as? HostError)?.message ?? error.localizedDescription) }
            return false
        }
    }

    // MARK: Files

    private func resolve(_ path: String?) throws -> (URL, String) {
        guard let path, path == "/sdcard" || path.hasPrefix("/sdcard/"), !path.contains("\0"), !path.contains("\\") else { throw HostError.rejected("Path outside shared folder") }
        let relative = path == "/sdcard" ? "" : String(path.dropFirst(8))
        var url = root
        if !relative.isEmpty {
            for part in relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
                guard !part.isEmpty, part != ".", part != "..", !part.hasPrefix(".skiff-"), part.utf8.count <= 255 else { throw HostError.rejected("Unsafe path") }
                url.appendPathComponent(part)
                if Self.status(url)?.link == true { throw HostError.rejected("Symbolic links are not shared") }
            }
        }
        return (url, relative.isEmpty ? "/sdcard" : "/sdcard/" + relative)
    }

    private func tree(_ file: URL, _ virtual: String, depth: Int, into rows: inout [[String: Any]]) throws {
        guard depth <= 128, rows.count < 250_000 else { throw HostError.rejected("Folder is too large or too deeply nested") }
        guard let info = Self.status(file) else { throw HostError.rejected("File is unavailable or unreadable") }
        guard !info.link else { throw HostError.rejected("Symbolic links are unsupported") }
        rows.append(info.json(virtual))
        guard info.directory else { return }
        for child in try FileManager.default.contentsOfDirectory(atPath: file.path) where !child.hasPrefix(".skiff-") {
            try tree(file.appendingPathComponent(child), virtual + "/" + child, depth: depth + 1, into: &rows)
        }
    }

    private struct Staged { let partial: URL, meta: URL, size: Int64, hash: String }

    /// Finds or creates the hidden staging pair for a resumable upload, mirroring the Android host.
    private func stage(_ target: URL, virtual: String, headers: [String: String]) throws -> Staged {
        let id = headers["x-skiff-transfer"] ?? "", hash = headers["x-skiff-sha256"] ?? ""
        guard let size = Int64(headers["x-skiff-size"] ?? ""), size >= 0, PeerInvitation.isDigest(id), PeerInvitation.isDigest(hash),
              id == id.lowercased(), hash == hash.lowercased() else { throw HostError.rejected("Invalid recovery information") }
        guard Self.status(target) == nil else { throw HostError.rejected("Destination already exists") }
        let parent = target.deletingLastPathComponent()
        guard Self.status(parent)?.directory == true else { throw HostError.rejected("Folder not writable") }
        let partial = parent.appendingPathComponent(".skiff-transfer-" + id + ".partial"), meta = parent.appendingPathComponent(".skiff-transfer-" + id + ".json")
        if Self.status(partial)?.link == true || Self.status(meta)?.link == true { throw HostError.rejected("Unsafe partial file") }
        if let saved = Self.status(meta) {
            guard saved.file, saved.size <= 8192,
                  let value = try JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as? [String: Any],
                  value["path"] as? String == virtual, (value["size"] as? NSNumber)?.int64Value == size, value["sha256"] as? String == hash,
                  let current = Self.status(partial), current.file, current.size <= size else { throw HostError.rejected("Partial file belongs to a different transfer") }
        } else {
            guard Self.createExclusive(partial) else { throw HostError.rejected("Unrelated partial file already exists") }
            do { try JSONSerialization.data(withJSONObject: ["path": virtual, "size": size, "sha256": hash]).write(to: meta, options: .withoutOverwriting) }
            catch { try? FileManager.default.removeItem(at: partial); throw error }
        }
        return Staged(partial: partial, meta: meta, size: size, hash: hash)
    }

    private func receive(_ target: URL, virtual: String, headers: [String: String], channel: Channel) async throws {
        guard let length = Int64(headers["content-length"] ?? ""), length >= 0 else { throw HostError.rejected("Missing upload size") }
        guard Self.status(target.deletingLastPathComponent())?.directory == true else { throw HostError.rejected("Folder not writable") }
        guard let id = headers["x-skiff-transfer"] else {
            // Uploads without recovery headers are staged privately and published only when complete.
            guard Self.status(target) == nil else { throw HostError.rejected("Destination already exists") }
            let partial = target.deletingLastPathComponent().appendingPathComponent(".skiff-transfer-\(UUID().uuidString).partial")
            guard Self.createExclusive(partial) else { throw HostError.rejected("Folder not writable") }
            defer { try? FileManager.default.removeItem(at: partial) }
            try await channel.copy(length, into: partial)
            try Self.publish(partial, as: target)
            return
        }
        lock.lock(); let claimed = activeUploads.insert(id).inserted; lock.unlock()
        guard claimed else { throw HostError.rejected("This upload is already in progress. Retry shortly") }
        defer { lock.lock(); activeUploads.remove(id); lock.unlock() }
        let upload = try stage(target, virtual: virtual, headers: headers)
        let offset = Int64(headers["x-skiff-offset"] ?? "") ?? -1
        guard offset == Self.status(upload.partial)?.size, length == upload.size - offset else { throw HostError.rejected("Resume offset changed. Retry this transfer") }
        try await channel.copy(length, into: upload.partial)
        guard Self.status(upload.partial)?.size == upload.size, try Self.hash(upload.partial).1 == upload.hash else {
            try? FileManager.default.removeItem(at: upload.partial); try? FileManager.default.removeItem(at: upload.meta)
            throw HostError.rejected("Verification failed. Retry to copy this file again")
        }
        try Self.publish(upload.partial, as: target)
        try? FileManager.default.removeItem(at: upload.meta)
    }

    /// Creates an empty file, failing if anything (including a link) already has that name.
    static func createExclusive(_ url: URL) -> Bool {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { return false }
        close(descriptor); return true
    }

    private static func publish(_ partial: URL, as target: URL) throws {
        let result = partial.path.withCString { from in target.path.withCString { to in renameatx_np(AT_FDCWD, from, AT_FDCWD, to, UInt32(RENAME_EXCL)) } }
        guard result == 0 else { throw HostError.rejected(errno == EEXIST ? "Destination already exists" : "Could not save the received file") }
    }

    struct Status {
        let directory: Bool, file: Bool, link: Bool, size: Int64, modified: timespec
        func json(_ path: String) -> [String: Any] { ["path": path, "directory": directory, "size": file ? size : 0] }
    }

    static func status(_ url: URL) -> Status? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        let type = info.st_mode & S_IFMT
        return Status(directory: type == S_IFDIR, file: type == S_IFREG, link: type == S_IFLNK, size: Int64(info.st_size), modified: info.st_mtimespec)
    }

    static func hash(_ file: URL) throws -> (Int64, String) {
        guard let before = status(file), before.file else { throw HostError.rejected("File unavailable") }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var digest = SHA256()
        while let bytes = try input.read(upToCount: 1024 * 1024), !bytes.isEmpty { digest.update(data: bytes) }
        guard let after = status(file), after.size == before.size, after.modified.tv_sec == before.modified.tv_sec,
              after.modified.tv_nsec == before.modified.tv_nsec else { throw HostError.rejected("Source changed during verification") }
        return (before.size, digest.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Splits `/v1/list?path=...`; query values are decoded like Java's URLDecoder ('+' is a space).
    static func parse(_ target: String) -> (String, String?) {
        let pieces = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var path: String?
        if pieces.count == 2 {
            for pair in pieces[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if kv.count == 2, kv[0] == "path" { path = kv[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding }
            }
        }
        return (String(pieces[0]), path)
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var difference = UInt8(x.count == y.count ? 0 : 1)
        for index in 0..<min(x.count, y.count) { difference |= x[index] ^ y[index] }
        return difference == 0
    }
}

enum HostError: Error {
    case rejected(String), closed
    var message: String { if case .rejected(let text) = self { return text }; return "Connection closed" }
}

/// Resolves a continuation or timer exactly once.
final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

/// Buffered reads and backpressured writes over one NWConnection, used by a single request loop.
final class Channel: @unchecked Sendable {
    let connection: NWConnection
    let queue: DispatchQueue
    private var buffer = Data()

    init(connection: NWConnection, queue: DispatchQueue) { self.connection = connection; self.queue = queue }

    private func fill(timeout: TimeInterval) async throws {
        let once = Once()
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let timer = DispatchWorkItem { [connection] in
                if once.claim() { connection.cancel(); continuation.resume(throwing: HostError.closed) }
            }
            queue.asyncAfter(deadline: .now() + timeout, execute: timer)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, error in
                timer.cancel()
                guard once.claim() else { return }
                if let data, !data.isEmpty { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? HostError.closed) }
            }
        }
        buffer.append(data)
    }

    func line(timeout: TimeInterval) async throws -> String {
        while true {
            if let newline = buffer.firstIndex(of: 10) {
                let row = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[buffer.index(after: newline)...])
                guard let text = String(data: row, encoding: .utf8) else { throw HostError.rejected("Invalid header encoding") }
                return text.replacingOccurrences(of: "\r", with: "")
            }
            guard buffer.count <= 8192 else { throw HostError.rejected("Header too long") }
            try await fill(timeout: timeout)
        }
    }

    /// Appends exactly `length` body bytes to `file`.
    func copy(_ length: Int64, into file: URL) async throws {
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        try output.seekToEnd()
        var remaining = length
        while remaining > 0 {
            if buffer.isEmpty { try await fill(timeout: 120) }
            let take = Int(min(Int64(buffer.count), remaining))
            try output.write(contentsOf: buffer.prefix(take))
            buffer = Data(buffer.dropFirst(take))
            remaining -= Int64(take)
        }
        try output.synchronize()
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    static func head(_ code: Int, type: String, length: Int64) -> Data {
        Data(("HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\n"
            + "Connection: \(code == 200 ? "keep-alive" : "close")\r\nKeep-Alive: timeout=3, max=128\r\n\r\n").utf8)
    }

    func reply(_ code: Int, text: String) async throws {
        let body = Data(text.utf8)
        try await send(Self.head(code, type: "text/plain", length: Int64(body.count)) + body)
    }

    func reply(_ code: Int, json: [String: Any]) async throws {
        let body = try JSONSerialization.data(withJSONObject: json)
        try await send(Self.head(code, type: "application/json", length: Int64(body.count)) + body)
    }

    func reply(_ code: Int, jsonArray: [[String: Any]]) async throws {
        let body = try JSONSerialization.data(withJSONObject: jsonArray)
        try await send(Self.head(code, type: "application/json", length: Int64(body.count)) + body)
    }
}
