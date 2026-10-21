import Foundation
import UniformTypeIdentifiers

struct TransferProgressParser {
    private var buffer = ""

    mutating func consume(_ chunk: String) -> Double? {
        buffer += chunk
        if buffer.count > 4096 { buffer = String(buffer.suffix(4096)) }
        guard let regex = try? NSRegularExpression(pattern: "\\[\\s*(\\d+(?:\\.\\d+)?)%\\]") else { return nil }
        let text = buffer as NSString
        guard let match = regex.matches(in: buffer, range: NSRange(location: 0, length: text.length)).last,
              let percent = Double(text.substring(with: match.range(at: 1))) else { return nil }
        return min(1, max(0, percent / 100))
    }
}

struct LiveTransferSpeed {
    let totalBytes: Double
    private var samples: [(time: Double, bytes: Double)]

    init(totalBytes: Double, startedAt: Double) {
        self.totalBytes = totalBytes
        samples = [(startedAt, 0)]
    }

    mutating func sample(fraction: Double, at time: Double) -> Double? {
        guard totalBytes > 0, time >= samples.last!.time else { return nil }
        let bytes = max(samples.last!.bytes, min(1, max(0, fraction)) * totalBytes)
        samples.append((time, bytes))
        while samples.count > 2 && samples[1].time <= time - 2 { samples.removeFirst() }
        guard let first = samples.first, time - first.time >= 0.5 else { return nil }
        return max(0, (bytes - first.bytes) / (time - first.time) / 1_000_000)
    }
}

func localTransferBytes(_ url: URL) throws -> Double {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
    try Task.checkCancellation()
    let values = try url.resourceValues(forKeys: keys)
    if values.isRegularFile == true { return Double(values.fileSize ?? 0) }
    guard values.isDirectory == true else { return 0 }
    var total: Double = 0
    var scanError: Error?
    guard let scanner = FileManager.default.enumerator(
        at: url,
        includingPropertiesForKeys: Array(keys),
        errorHandler: { _, error in scanError = error; return false }
    ) else { return 0 }
    for case let file as URL in scanner {
        try Task.checkCancellation()
        let value = try file.resourceValues(forKeys: keys)
        if value.isRegularFile == true { total += Double(value.fileSize ?? 0) }
    }
    if let scanError { throw scanError }
    return total
}

let phoneDragType = UTType(exportedAs: "local.personal.PhoneBridge.phone-files")
let macDragType = UTType(exportedAs: "local.personal.PhoneBridge.mac-files")

struct DragFiles: Codable {
    let device: String
    let paths: [String]
}

struct PhoneFile: Identifiable, Hashable {
    let path: String
    let isDirectory: Bool
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

struct TransferJob: Identifiable {
    enum Operation {
        case download([PhoneFile], URL)
        case upload([URL], String)
    }

    let id = UUID()
    let device: String
    let operation: Operation
    let localMount: MountBinding?

    init(device: String, operation: Operation, localMount: MountBinding? = nil) {
        self.device = device; self.operation = operation; self.localMount = localMount
    }

    var title: String {
        switch operation {
        case .download(let files, _): return "To Mac · " + files.map(\.name).joined(separator: ", ")
        case .upload(let files, _): return "To phone · " + files.map(\.lastPathComponent).joined(separator: ", ")
        }
    }

    var target: String {
        switch operation {
        case .download(_, let folder): return folder.path
        case .upload(_, let folder): return folder
        }
    }
}

struct Phone: Identifiable, Hashable {
    let id: String
    let name: String
}

struct PhoneStorage: Identifiable, Hashable {
    let id: String
    let name: String
    static let internalStorage = PhoneStorage(id: "/sdcard", name: "Internal storage")

    static func discover(from output: String) -> [PhoneStorage] {
        var result = [internalStorage]
        for row in output.split(separator: "\n") {
            let fields = row.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard fields.count >= 3, fields[0].hasPrefix("public:"),
                  fields[1] == "mounted" || fields[1] == "mounted_ro",
                  fields[2] != "null",
                  fields[2].range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil else { continue }
            let path = "/storage/" + fields[2]
            guard !result.contains(where: { $0.id == path }) else { continue }
            let count = result.count
            let name = count == 1 ? "Memory card" : "Memory card \(count)"
            result.append(PhoneStorage(id: path, name: name + (fields[1] == "mounted_ro" ? " (read only)" : "")))
        }
        return result
    }
}

enum BridgeError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}

func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func validatedFolderName(_ input: String) throws -> String {
    let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), name.utf8.count <= 255,
          name.rangeOfCharacter(from: .controlCharacters) == nil else {
        throw BridgeError.message("Enter a folder name without slashes or control characters (up to 255 bytes).")
    }
    return name
}
