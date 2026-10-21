import Foundation
import Security
import CryptoKit

struct WirelessPairing: Equatable {
    let host: String
    let port: Int
    let token: String
    let fingerprint: String
    init(link: String) throws {
        guard let url = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "phonebridge", url.host == "pair" else { throw BridgeError.message("Scan the pairing QR or paste the pairing link shown in the Android app.") }
        func value(_ name: String) -> String { url.queryItems?.first(where: { $0.name == name })?.value ?? "" }
        host = value("host"); port = Int(value("port")) ?? 0; token = value("token"); fingerprint = value("pin").lowercased()
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.map(String.init).joined(separator: ".") == host, octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }), host.split(separator: ".").count == 4,
              octets[0] == 10 || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 172 && (16...31).contains(octets[1])) || octets[0] == 127 || (octets[0] == 169 && octets[1] == 254),
              (1024...65535).contains(port), token.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil,
              fingerprint.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw BridgeError.message("Invalid local pairing link. Generate a new QR in the Android app.") }
    }
    var identifier: String { "wireless:\(host):\(port)" }
    var executable: String {
        var parts = URLComponents(); parts.scheme = "phonebridge"; parts.host = "pair"
        parts.queryItems = [URLQueryItem(name: "host", value: host), URLQueryItem(name: "port", value: String(port)), URLQueryItem(name: "token", value: token), URLQueryItem(name: "pin", value: fingerprint)]
        return parts.string!
    }
}

struct WirelessEntry: Codable { let path: String; let directory: Bool; let size: Int64 }
struct WirelessStorage: Codable { let path: String; let name: String }
struct WirelessInfo: Codable {
    let name: String
    let storages: [WirelessStorage]
    let platform: String?
    let capabilities: [String]?
    let permissions: [String]?
    var allowsWrite: Bool { permissions?.contains("write") ?? true }
    var allowsDelete: Bool { permissions?.contains("delete") ?? true }
}

// One client per command keeps browsing and size checks independent of cancellation.
final class WirelessClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let pairing: WirelessPairing
    private let state = NSLock()
    private var cancelled = false
    private var currentTask: URLSessionTask?
    private var peerTransfer: PeerTransferProcess?
    private var received = Data()
    private var file: FileHandle?
    private var requestError: Error?
    private var response: HTTPURLResponse?
    private var completed = DispatchSemaphore(value: 0)
    private var byteCallback: ((Int64) -> Void)?
    private var count: Int64 = 0
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120; config.timeoutIntervalForResource = 3600
        config.httpShouldSetCookies = false; config.urlCache = nil
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    init(_ pairing: WirelessPairing) { self.pairing = pairing }
    func close() { session.invalidateAndCancel() }
    func cancel() { state.lock(); cancelled = true; let task = currentTask; let peer = peerTransfer; state.unlock(); task?.cancel(); peer?.cancel() }
    func checkCancelled() throws { state.lock(); let value = cancelled; state.unlock(); if value { throw BridgeError.message("Transfer cancelled. Partial files may remain.") } }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust, let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let certificate = chain.first else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        let data = SecCertificateCopyData(certificate) as Data
        let pin = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard pin == pairing.fingerprint else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            if let file, response?.statusCode == 200 { try file.write(contentsOf: data) }
            else { guard received.count + data.count < 64 * 1024 * 1024 else { throw BridgeError.message("Phone response is too large.") }; received.append(data) }
            count += Int64(data.count); byteCallback?(count)
        } catch { requestError = error; dataTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) { byteCallback?(totalBytesSent) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { if requestError == nil { requestError = error }; completed.signal() }
    @discardableResult func request(_ endpoint: String, path: String? = nil, method: String = "GET", download: URL? = nil, upload: URL? = nil, progress: ((Int64) -> Void)? = nil) throws -> Data {
        try checkCancelled()
        var url = URLComponents(); url.scheme = "https"; url.host = pairing.host; url.port = pairing.port; url.path = "/v1/" + endpoint
        if let path { url.queryItems = [URLQueryItem(name: "path", value: path)] }
        var req = URLRequest(url: url.url!); req.httpMethod = method
        req.setValue("Bearer " + pairing.token, forHTTPHeaderField: "Authorization")
        received = Data(); requestError = nil; response = nil; count = 0; byteCallback = progress; completed = DispatchSemaphore(value: 0)
        if let download { file = try FileHandle(forWritingTo: download) }
        defer { try? file?.close(); file = nil; byteCallback = nil }
        let task: URLSessionTask = upload.map { session.uploadTask(with: req, fromFile: $0) } ?? session.dataTask(with: req)
        state.lock(); currentTask = task; let stopped = cancelled; state.unlock()
        if stopped { throw BridgeError.message("Transfer cancelled.") }
        task.resume(); completed.wait()
        state.lock(); currentTask = nil; state.unlock()
        try checkCancelled()
        if let requestError { throw BridgeError.message("Wireless connection failed: \(requestError.localizedDescription). Keep the phone app open and both devices on the same Wi-Fi or hotspot.") }
        guard let response, (200...299).contains(response.statusCode) else {
            let detail = String(data: received, encoding: .utf8) ?? "Request failed"
            throw BridgeError.message("Phone: \(detail.prefix(300))")
        }
        if download != nil, response.expectedContentLength >= 0, count != response.expectedContentLength { throw BridgeError.message("Incomplete download; check the partial file before retrying.") }
        return received
    }
    func info() throws -> WirelessInfo { try JSONDecoder().decode(WirelessInfo.self, from: request("info")) }
    func entries(_ endpoint: String, _ path: String) throws -> [WirelessEntry] { try JSONDecoder().decode([WirelessEntry].self, from: request(endpoint, path: path)) }
    static func firstQuotedPath(_ script: String) throws -> String {
        let chars = Array(script); guard var i = chars.firstIndex(of: "'") else { throw BridgeError.message("Unsupported wireless operation.") }; i += 1; var result = ""
        while i < chars.count {
            if chars[i] == "'" {
                if i + 3 < chars.count && chars[i+1] == "\\" && chars[i+2] == "'" && chars[i+3] == "'" { result.append("'"); i += 4; continue }
                return result
            }
            result.append(chars[i]); i += 1
        }
        throw BridgeError.message("Invalid folder path.")
    }
    static func relative(_ child: String, under parent: String) throws -> String {
        guard child.hasPrefix(parent + "/") else { throw BridgeError.message("File path does not belong to the selected folder: \(child) (folder: \(parent)).") }
        let relative = String(child.dropFirst(parent.count + 1))
        guard !relative.isEmpty, !relative.split(separator: "/").contains(".."), !relative.contains("\0") else { throw BridgeError.message("Unsafe phone file path.") }
        return relative
    }
    func run(_ input: [String], output: (@Sendable (String) -> Void)?) throws -> String {
        var args = input
        if args.first == "-s" { args.removeFirst(2) }
        guard let verb = args.first else { throw BridgeError.message("Missing operation.") }
        if verb == "devices" { let device = try info(); return "List of devices attached\n\(pairing.identifier) device model:\(device.name.replacingOccurrences(of: " ", with: "_"))\n" }
        if verb == "shell" {
            let script = args.dropFirst().joined(separator: " ")
            if script == "sm list-volumes public" { return try info().storages.filter { $0.path != "/sdcard" }.map { "public:0 mounted \(($0.path as NSString).lastPathComponent)" }.joined(separator: "\n") }
            let path = try Self.firstQuotedPath(script)
            if script.hasPrefix("[ -d ") { return try entries("list", path).map { ($0.directory ? "D" : "F") + "\t" + $0.path }.joined(separator: "\n") }
            if script.hasPrefix("find ") || script.hasPrefix("stat ") { return try entries("tree", path).filter { !$0.directory }.map { String($0.size) }.joined(separator: "\n") }
            if script.hasPrefix("if [ -e ") { let data = try request("exists", path: path); return String(data: data, encoding: .utf8) ?? "" }
            if script.hasPrefix("mkdir -- ") { try request("mkdir", path: path, method: "POST"); return "" }
            if script.hasPrefix("rm -r -- ") { try request("delete", path: path, method: "POST"); return "" }
            throw BridgeError.message("Unsupported wireless operation.")
        }
        if PeerRuntime.available, try info().capabilities?.contains("resume-upload") == true {
            let operands = args.dropFirst().filter { $0 != "-a" }
            guard operands.count == 2 else { throw BridgeError.message("Invalid transfer.") }
            let helper = PeerTransferProcess()
            state.lock(); peerTransfer = helper; let stopped = cancelled; state.unlock()
            defer { state.lock(); peerTransfer = nil; state.unlock() }
            if stopped { helper.cancel() }
            return try helper.run(pairing, upload: verb == "push", source: operands[0], parent: operands[1], output: output)
        }
        let start = ProcessInfo.processInfo.systemUptime; var transferred: Int64 = 0; var last = start
        func emit(_ bytes: Int64, _ total: Int64) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - last >= 0.15 || bytes == total { output?(String(format: "[%.3f%%]\n", total > 0 ? min(100, Double(bytes) / Double(total) * 100) : 100)); last = now }
        }
        if verb == "pull" {
            let operands = args.dropFirst().filter { $0 != "-a" }; guard operands.count == 2 else { throw BridgeError.message("Invalid download.") }
            let source = operands[0]; let target = URL(fileURLWithPath: operands[1]).appendingPathComponent((source as NSString).lastPathComponent)
            guard !FileManager.default.fileExists(atPath: target.path) else { throw BridgeError.message("Destination already exists.") }
            let tree = try entries("tree", source); guard let root = tree.first(where: { $0.path == source }) else { throw BridgeError.message("Source is unavailable.") }
            let total = tree.filter { !$0.directory }.reduce(Int64(0)) { $0 + $1.size }
            if root.directory { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false) }
            for entry in tree {
                try checkCancelled()
                let dest = entry.path == source ? target : target.appendingPathComponent(try Self.relative(entry.path, under: source))
                if entry.directory { if entry.path != source { try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true) }; continue }
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: dest, options: .withoutOverwriting)
                let before = transferred
                try request("file", path: entry.path, download: dest, progress: { emit(before + $0, total) })
                let bytes = try dest.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard Int64(bytes) == entry.size else { throw BridgeError.message("Source changed or download incomplete: \(entry.path)") }
                transferred += entry.size; emit(transferred, total)
            }
        } else if verb == "push" {
            guard args.count == 3 else { throw BridgeError.message("Invalid upload.") }
            let selectedSource = URL(fileURLWithPath: args[1])
            if (try selectedSource.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true { throw BridgeError.message("Wireless uploads do not support symbolic links.") }
            let source = selectedSource.resolvingSymlinksInPath(); let base = args[2].trimmingCharacters(in: CharacterSet(charactersIn: "/")); let remote = "/" + base + "/" + source.lastPathComponent
            let dir = (try source.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true
            var files = [source]
            if dir {
                var scanError: Error?
                guard let scan = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey], errorHandler: { _, error in scanError = error; return false }) else { throw BridgeError.message("Cannot scan folder.") }
                files += scan.allObjects.compactMap { $0 as? URL }
                if let scanError { throw scanError }
            }
            // Symlinks are never followed outside the selected folder.
            for file in files { if (try file.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true { throw BridgeError.message("Wireless uploads do not support symbolic links.") } }
            let total = Int64(try localTransferBytes(source))
            for file in files {
                try checkCancelled()
                let dest = file == source ? remote : remote + "/" + (try Self.relative(file.resolvingSymlinksInPath().path, under: source.path))
                if (try file.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true { try request("mkdir", path: dest, method: "POST"); continue }
                let before = transferred; let bytes = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                try request("file", path: dest, method: "PUT", upload: file, progress: { emit(before + $0, total) })
                transferred += bytes; emit(transferred, total)
            }
        } else { throw BridgeError.message("Unsupported wireless operation.") }
        output?("[100%]\n")
        return String(format: "Wireless copy complete · %.1f MB/s", Double(transferred) / max(0.001, ProcessInfo.processInfo.systemUptime - start) / 1_000_000)
    }
}
