import Foundation
import Darwin

public final class MobilePeer: @unchecked Sendable {
    public let invitation: PeerInvitation
    private let transport: PeerTransport
    private let recovery: URL
    private struct HashInfo: Decodable { let size: Int64; let sha256: String }
    private struct Offset: Decodable { let offset: Int64 }
    private struct Journal: Codable { let partial: String; let sha256: String }

    public init(invitation: PeerInvitation, recoveryDirectory: URL) {
        self.invitation = invitation
        self.recovery = recoveryDirectory
        transport = PeerTransport(pin: invitation.pin)
    }

    public func close() { transport.close() }

    private func request(_ endpoint: String, path: String? = nil, method: String = "GET", headers: [String: String] = [:]) throws -> URLRequest {
        if let path { try PeerFiles.path(path) }
        var url = URLComponents()
        url.scheme = "https"; url.host = invitation.host; url.port = invitation.port
        url.path = "/v1/" + endpoint
        if let path {
            url.queryItems = [URLQueryItem(name: "path", value: path)]
            // Hosts decode queries like Java's URLDecoder, where a literal '+' means a space.
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let address = url.url else { throw PeerError.unsafePath }
        var request = URLRequest(url: address)
        request.httpMethod = method
        request.setValue("Bearer " + invitation.token, forHTTPHeaderField: "Authorization")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    public func info() async throws -> PeerInfo {
        let value = try JSONDecoder().decode(PeerInfo.self, from: await transport.request(request("info")))
        guard !value.storages.isEmpty,
              Set(value.capabilities ?? []).isSuperset(of: ["sha256", "range", "resume-upload"]) else { throw PeerError.unsupported }
        for storage in value.storages { try PeerFiles.path(storage.path) }
        return value
    }

    public func list(_ parent: String) async throws -> [PeerEntry] {
        let rows = try JSONDecoder().decode([PeerEntry].self, from: await transport.request(request("list", path: parent)))
        var seen = Set<String>()
        for entry in rows {
            try PeerFiles.path(entry.path)
            guard (entry.path as NSString).deletingLastPathComponent == parent,
                  entry.size >= 0, seen.insert(entry.path).inserted else { throw PeerError.unsafePath }
        }
        return rows.sorted { $0.directory != $1.directory ? $0.directory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func hash(_ path: String) async throws -> HashInfo {
        let result = try JSONDecoder().decode(HashInfo.self, from: await transport.request(request("hash", path: path)))
        guard result.size >= 0, PeerInvitation.isDigest(result.sha256) else { throw PeerError.verification }
        return result
    }

    public func send(file: URL, to parent: String, progress: @escaping @Sendable (PeerProgress) -> Void = { _ in }) async throws {
        try PeerFiles.name(file.lastPathComponent)
        try PeerFiles.path(parent)
        try Task.checkCancellation()
        progress(PeerProgress(phase: .preparing, copied: 0, total: 0))
        let sourceValues = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(sourceValues.fileSize ?? 0)
        let digest = try PeerFiles.digest(file)
        let target = parent + "/" + file.lastPathComponent
        let id = PeerFiles.key(invitation.pin + "\n" + target + "\n" + digest)
        let headers = ["X-Skiff-Transfer": id, "X-Skiff-Sha256": digest, "X-Skiff-Size": String(size)]
        let status = try JSONDecoder().decode(Offset.self, from: await transport.request(request("upload-status", path: target, headers: headers)))
        guard (0...size).contains(status.offset) else { throw PeerError.interrupted }
        try Task.checkCancellation()
        let body = status.offset == 0 ? file : try Self.tail(of: file, offset: status.offset, length: size - status.offset)
        defer { if body != file { try? FileManager.default.removeItem(at: body) } }
        var uploadHeaders = headers
        uploadHeaders["X-Skiff-Offset"] = String(status.offset)
        uploadHeaders["Content-Length"] = String(size - status.offset)
        progress(PeerProgress(phase: .copying, copied: status.offset, total: size))
        _ = try await transport.request(request("file", path: target, method: "PUT", headers: uploadHeaders), upload: body) { bytes in
            progress(PeerProgress(phase: .copying, copied: status.offset + bytes, total: size))
        }
        progress(PeerProgress(phase: .verifying, copied: size, total: size))
        let currentValues = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let received = try await hash(target)
        guard currentValues.fileSize == sourceValues.fileSize,
              currentValues.contentModificationDate == sourceValues.contentModificationDate,
              try PeerFiles.digest(file) == digest, received.size == size, received.sha256.lowercased() == digest else { throw PeerError.verification }
        try Task.checkCancellation()
        progress(PeerProgress(phase: .complete, copied: size, total: size))
    }

    public func receive(path: String, into parent: URL, progress: @escaping @Sendable (PeerProgress) -> Void = { _ in }) async throws -> URL {
        try PeerFiles.path(path)
        let name = (path as NSString).lastPathComponent
        try PeerFiles.name(name)
        guard try parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw PeerError.unsafePath }
        let target = parent.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: target.path) else { throw PeerError.conflict }
        progress(PeerProgress(phase: .preparing, copied: 0, total: 0))
        let expected = try await hash(path)
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
        let id = PeerFiles.key(invitation.pin + "\n" + path + "\n" + target.standardizedFileURL.path + "\n" + expected.sha256)
        let partial = parent.appendingPathComponent(".skiff-mobile-" + id + ".partial")
        let journal = recovery.appendingPathComponent(id + ".json")
        if FileManager.default.fileExists(atPath: journal.path) {
            let values = try journal.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) <= 8192 else { throw PeerError.unsafePath }
            let saved = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journal))
            guard saved.partial == partial.lastPathComponent, saved.sha256 == expected.sha256 else { throw PeerError.unsafePath }
        } else {
            try Data().write(to: partial, options: .withoutOverwriting)
            do {
                try JSONEncoder().encode(Journal(partial: partial.lastPathComponent, sha256: expected.sha256))
                    .write(to: journal, options: .withoutOverwriting)
            } catch { try FileManager.default.removeItem(at: partial); throw error }
        }
        let values = try partial.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let offset = Int64(values.fileSize ?? 0)
        guard values.isRegularFile == true, values.isSymbolicLink != true, (0...expected.size).contains(offset) else { throw PeerError.unsafePath }
        progress(PeerProgress(phase: .copying, copied: offset, total: expected.size))
        if offset < expected.size {
            let request = try request("file", path: path, headers: ["Range": "bytes=\(offset)-"])
            _ = try await transport.request(request, download: partial, expectedBytes: expected.size - offset) { bytes in
                progress(PeerProgress(phase: .copying, copied: offset + bytes, total: expected.size))
            }
        }
        try Task.checkCancellation()
        progress(PeerProgress(phase: .verifying, copied: expected.size, total: expected.size))
        guard try PeerFiles.digest(partial) == expected.sha256.lowercased() else {
            try FileManager.default.removeItem(at: partial)
            try FileManager.default.removeItem(at: journal)
            throw PeerError.verification
        }
        try Task.checkCancellation()
        let result = partial.path.withCString { from in target.path.withCString { to in
            renameatx_np(AT_FDCWD, from, AT_FDCWD, to, UInt32(RENAME_EXCL))
        } }
        guard result == 0 else {
            if errno == EEXIST { throw PeerError.conflict }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        try FileManager.default.removeItem(at: journal)
        progress(PeerProgress(phase: .complete, copied: expected.size, total: expected.size))
        return target
    }

    private static func tail(of source: URL, offset: Int64, length: Int64) throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("skiff-upload-\(UUID().uuidString)")
        try Data().write(to: target, options: .withoutOverwriting)
        do {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            try input.seek(toOffset: UInt64(offset))
            var remaining = length
            while remaining > 0 {
                try Task.checkCancellation()
                guard let bytes = try input.read(upToCount: Int(min(remaining, 1024 * 1024))), !bytes.isEmpty else { throw PeerError.interrupted }
                try output.write(contentsOf: bytes)
                remaining -= Int64(bytes.count)
            }
            try output.synchronize()
            return target
        } catch { try FileManager.default.removeItem(at: target); throw error }
    }
}
