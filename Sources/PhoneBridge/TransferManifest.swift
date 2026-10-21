import Foundation
import CryptoKit

struct TransferManifest: Equatable, Sendable {
    enum Kind: String, Sendable {
        case file = "F"
        case directory = "D"
    }

    struct Entry: Equatable, Sendable {
        let relativePath: String
        let kind: Kind
        let size: Int64
        let sha256: String?
    }

    let entries: [Entry]

    func mismatch(comparedTo actual: TransferManifest) -> String {
        let expectedByPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.relativePath, $0) })
        let actualByPath = Dictionary(uniqueKeysWithValues: actual.entries.map { ($0.relativePath, $0) })
        for path in Set(expectedByPath.keys).union(actualByPath.keys).sorted() {
            let display = path.isEmpty ? "transfer root" : path
            guard let expected = expectedByPath[path] else { return "unexpected item \(display)" }
            guard let received = actualByPath[path] else { return "missing item \(display)" }
            if expected.kind != received.kind { return "type mismatch for \(display)" }
            if expected.size != received.size { return "size mismatch for \(display)" }
            if expected.sha256 != received.sha256 { return "SHA-256 mismatch for \(display)" }
        }
        return "unknown manifest mismatch"
    }

    static func local(at root: URL) throws -> TransferManifest {
        let root = root.standardizedFileURL
        let rootValues = try checkedValues(root)
        var urls = [root]
        if rootValues.isDirectory == true {
            var scanError: Error?
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: Array(manifestKeys),
                options: [],
                errorHandler: { _, error in scanError = error; return false }
            ) else {
                throw BridgeError.message("Could not inspect \(root.lastPathComponent).")
            }
            for case let child as URL in enumerator {
                try Task.checkCancellation()
                urls.append(child)
            }
            if let scanError { throw scanError }
        }

        var entries: [Entry] = []
        for url in urls {
            try Task.checkCancellation()
            let relative = relativePath(of: url, beneath: root)
            try validate(relativePath: relative)
            let values = try checkedValues(url)
            if !relative.isEmpty, values.isRegularFile == true, isAppleDoubleSidecar(url) {
                continue
            }
            if values.isSymbolicLink == true {
                throw BridgeError.message("Symbolic links cannot be copied over USB: \(displayPath(relative, root: root)).")
            }
            if values.isDirectory == true {
                entries.append(Entry(relativePath: relative, kind: .directory, size: 0, sha256: nil))
            } else if values.isRegularFile == true {
                let beforeSize = Int64(values.fileSize ?? 0)
                let beforeDate = values.contentModificationDate
                let digest = try hash(url)
                let after = try url.resourceValues(forKeys: manifestKeys)
                guard after.isRegularFile == true,
                      after.isSymbolicLink != true,
                      Int64(after.fileSize ?? 0) == beforeSize,
                      after.contentModificationDate == beforeDate else {
                    throw BridgeError.message("A source file changed while it was being verified: \(displayPath(relative, root: root)).")
                }
                entries.append(Entry(relativePath: relative, kind: .file, size: beforeSize, sha256: digest))
            } else {
                throw BridgeError.message("Unsupported file type in USB transfer: \(displayPath(relative, root: root)).")
            }
        }
        return TransferManifest(entries: entries.sorted { $0.relativePath < $1.relativePath })
    }

    static func parseRemote(_ output: String, rootName: String) throws -> TransferManifest {
        try validateName(rootName)
        let records = output.split(separator: "\0", omittingEmptySubsequences: true)
        var entries: [Entry] = []
        var seen = Set<String>()
        for rawRecord in records {
            let fields = rawRecord.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 2, let kind = Kind(rawValue: fields[0]) else {
                throw BridgeError.message("Android returned an invalid USB verification manifest.")
            }
            let rootedPath = fields[1]
            let relative: String
            if rootedPath == rootName {
                relative = ""
            } else if rootedPath.hasPrefix(rootName + "/") {
                relative = String(rootedPath.dropFirst(rootName.count + 1))
            } else {
                throw BridgeError.message("Android returned a path outside the item being verified.")
            }
            try validate(relativePath: relative)
            guard seen.insert(relative).inserted else {
                throw BridgeError.message("Android returned a duplicate path while verifying the transfer.")
            }
            switch kind {
            case .directory:
                guard fields.count == 2 else {
                    throw BridgeError.message("Android returned an invalid folder record while verifying the transfer.")
                }
                entries.append(Entry(relativePath: relative, kind: .directory, size: 0, sha256: nil))
            case .file:
                guard fields.count == 4,
                      let size = Int64(fields[2]), size >= 0,
                      fields[3].range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) != nil else {
                    throw BridgeError.message("Android returned an invalid file record while verifying the transfer.")
                }
                entries.append(Entry(relativePath: relative, kind: .file, size: size, sha256: fields[3].lowercased()))
            }
        }
        guard !entries.isEmpty, entries.contains(where: { $0.relativePath.isEmpty }) else {
            throw BridgeError.message("Android did not return a complete USB verification manifest.")
        }
        return TransferManifest(entries: entries.sorted { $0.relativePath < $1.relativePath })
    }

    static func remoteScript(for path: String) throws -> String {
        let rootName = (path as NSString).lastPathComponent
        try validateName(rootName)
        let root = shellQuote(path)
        return """
        root=\(root)
        [ -e "$root" ] || { echo 'USB source is no longer available.' >&2; exit 61; }
        [ ! -L "$root" ] || { echo 'Symbolic links cannot be copied over USB.' >&2; exit 62; }
        parent="$(dirname -- "$root")"
        base="$(basename -- "$root")"
        cd -- "$parent" || exit 63
        find "$base" -print0 | while IFS= read -r -d '' item; do
            if [ "$item" != "$base" ] && [ -f "$item" ]; then
                name="$(basename -- "$item")"
                case "$name" in
                    ._*)
                        magic="$(od -An -tx1 -N4 -- "$item" | tr -d '[:space:]')" || exit 64
                        [ "$magic" = 00051607 ] && continue
                        ;;
                esac
            fi
            if [ -L "$item" ]; then
                echo 'Symbolic links cannot be copied over USB.' >&2
                exit 62
            elif [ -d "$item" ]; then
                printf 'D\\t%s\\0' "$item"
            elif [ -f "$item" ]; then
                before="$(stat -c '%s:%Y' -- "$item")" || exit 64
                size="${before%%:*}"
                hash="$(sha256sum -- "$item")" || exit 65
                hash="${hash%% *}"
                after="$(stat -c '%s:%Y' -- "$item")" || exit 64
                [ "$before" = "$after" ] || { echo 'A source file changed during USB verification.' >&2; exit 66; }
                printf 'F\\t%s\\t%s\\t%s\\0' "$item" "$size" "$hash"
            else
                echo 'Unsupported file type in USB transfer.' >&2
                exit 67
            fi
        done
        """
    }

    private static let manifestKeys: Set<URLResourceKey> = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .fileSizeKey,
        .contentModificationDateKey
    ]

    private static func checkedValues(_ url: URL) throws -> URLResourceValues {
        do {
            return try url.resourceValues(forKeys: manifestKeys)
        } catch {
            throw BridgeError.message("Could not inspect \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private static func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while true {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
            digest.update(data: data)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isAppleDoubleSidecar(_ url: URL) -> Bool {
        guard url.lastPathComponent.hasPrefix("._"),
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data([0x00, 0x05, 0x16, 0x07])
    }

    private static func relativePath(of url: URL, beneath root: URL) -> String {
        if url.standardizedFileURL == root { return "" }
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return String(url.standardizedFileURL.path.dropFirst(rootPath.count))
    }

    private static func validate(relativePath: String) throws {
        if relativePath.isEmpty { return }
        if relativePath.contains("\t") || relativePath.contains("\n") || relativePath.contains("\r") {
            throw BridgeError.message("USB transfer does not support tabs or newlines in file names.")
        }
        for component in relativePath.split(separator: "/", omittingEmptySubsequences: false) {
            if component == "." || component == ".." || component.isEmpty {
                throw BridgeError.message("USB transfer contains an invalid relative path.")
            }
        }
    }

    private static func validateName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.contains("\t"), !name.contains("\n"), !name.contains("\r") else {
            throw BridgeError.message("USB transfer does not support this file name.")
        }
    }

    private static func displayPath(_ relative: String, root: URL) -> String {
        relative.isEmpty ? root.lastPathComponent : relative
    }
}
