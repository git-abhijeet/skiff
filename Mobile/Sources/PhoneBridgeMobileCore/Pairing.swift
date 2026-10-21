import Foundation
import CryptoKit

public enum PeerError: LocalizedError {
    case invalidLink, unsafePath, interrupted, verification, conflict, unsupported
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .invalidLink: return "Use a fresh PhoneBridge pairing link from a device on your local Wi-Fi."
        case .unsafePath: return "This file name or remote path is not safe to copy."
        case .interrupted: return "Transfer interrupted. Keep both apps open and retry the same file to resume."
        case .verification: return "SHA-256 verification failed. Nothing unverified was published."
        case .conflict: return "The destination already exists. Choose another folder or file name."
        case .unsupported: return "Update the Android PhoneBridge app to a version supporting verified transfers."
        case .rejected(let detail): return detail
        }
    }
}

public struct PeerInvitation: Equatable, Sendable {
    public let host: String
    public let port: Int
    public let token: String
    public let pin: String

    public init(link: String) throws {
        guard let url = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "phonebridge", url.host == "pair", url.user == nil, url.password == nil,
              url.fragment == nil, url.port == nil, url.path.isEmpty else { throw PeerError.invalidLink }
        func field(_ name: String) throws -> String {
            let values = (url.queryItems ?? []).filter { $0.name == name }
            guard values.count == 1, let value = values[0].value else { throw PeerError.invalidLink }
            return value
        }
        host = try field("host")
        let numbers = host.split(separator: ".").compactMap { Int($0) }
        guard numbers.count == 4, numbers.allSatisfy({ (0...255).contains($0) }),
              numbers.map(String.init).joined(separator: ".") == host,
              numbers[0] == 10 || numbers[0] == 127 ||
                (numbers[0] == 192 && numbers[1] == 168) ||
                (numbers[0] == 172 && (16...31).contains(numbers[1])) ||
                (numbers[0] == 169 && numbers[1] == 254),
              let parsedPort = Int(try field("port")), (1024...65535).contains(parsedPort) else { throw PeerError.invalidLink }
        port = parsedPort
        token = try field("token")
        pin = try field("pin").lowercased()
        guard Self.isDigest(token), Self.isDigest(pin) else { throw PeerError.invalidLink }
    }

    static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.allSatisfy { "0123456789abcdefABCDEF".contains($0) }
    }
}

public struct PeerStorage: Codable, Sendable, Hashable {
    public let path: String
    public let name: String
}

public struct PeerInfo: Codable, Sendable {
    public let name: String
    public let platform: String?
    public let storages: [PeerStorage]
    public let permissions: [String]?
    public let capabilities: [String]?
    public var allowsUploads: Bool { permissions?.contains("write") == true }
}

public struct PeerEntry: Codable, Sendable, Hashable, Identifiable {
    public let path: String
    public let directory: Bool
    public let size: Int64
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

public struct PeerProgress: Sendable {
    public enum Phase: Sendable { case preparing, copying, verifying, complete }
    public let phase: Phase
    public let copied: Int64
    public let total: Int64
    public var fraction: Double? {
        if phase == .complete { return 1 }
        guard phase == .copying, total > 0 else { return nil }
        return min(0.99, Double(copied) / Double(total))
    }
}

enum PeerFiles {
    static func name(_ value: String) throws {
        guard !value.isEmpty, value != ".", value != "..", value.utf8.count <= 255,
              !value.contains("/"), !value.contains("\\"),
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              !value.hasPrefix(".phonebridge-transfer-") else { throw PeerError.unsafePath }
    }

    static func path(_ value: String) throws {
        guard value.hasPrefix("/"), !value.hasSuffix("/"), !value.contains("//") else { throw PeerError.unsafePath }
        for part in value.dropFirst().split(separator: "/", omittingEmptySubsequences: false) { try name(String(part)) }
    }

    static func digest(_ file: URL) throws -> String {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw PeerError.unsafePath }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            guard let bytes = try input.read(upToCount: 1024 * 1024), !bytes.isEmpty else { break }
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func key(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
