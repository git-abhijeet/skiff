import Foundation
import Darwin

enum LocalCopyService {
    struct Update: Sendable {
        enum Phase: Sendable { case preparing, copying, verifying, complete }
        let phase: Phase
        let name: String
        let copiedBytes: Int64
        let totalBytes: Int64

        var fraction: Double? {
            if phase == .complete { return 1 }
            guard phase == .copying, totalBytes > 0 else { return nil }
            return min(0.99, Double(copiedBytes) / Double(totalBytes))
        }
    }

    static func copy(
        sources: [URL], into destination: URL,
        progress: @Sendable (Update) throws -> Void = { _ in }
    ) throws {
        try copy(sources: sources, into: destination, validateStorage: {}, progress: progress)
    }

    static func copy(
        sources: [URL], into destination: URL,
        validateStorage: @Sendable () throws -> Void,
        progress: @Sendable (Update) throws -> Void = { _ in }
    ) throws {
        let manager = FileManager.default
        try validateStorage()
        let parent = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard try parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw BridgeError.message("Choose an available destination folder first.")
        }
        guard !sources.isEmpty else { return }
        guard Set(sources.map(\.lastPathComponent)).count == sources.count else {
            throw BridgeError.message("The selection contains duplicate destination names.")
        }
        var plans: [(source: URL, manifest: TransferManifest)] = []
        var total: Int64 = 0
        for source in sources {
            try validateStorage()
            try Task.checkCancellation()
            try progress(Update(phase: .preparing, name: source.lastPathComponent, copiedBytes: 0, totalBytes: 0))
            let resolved = source.standardizedFileURL.resolvingSymlinksInPath()
            guard parent != resolved, !parent.path.hasPrefix(resolved.path + "/") else {
                throw BridgeError.message("A folder cannot be copied into itself or one of its own subfolders.")
            }
            let target = parent.appendingPathComponent(source.lastPathComponent)
            guard !manager.fileExists(atPath: target.path) else {
                throw BridgeError.message("‘\(source.lastPathComponent)’ already exists. Choose another destination; nothing was overwritten.")
            }
            let manifest = try TransferManifest.local(at: source)
            total += manifest.entries.reduce(0) { $0 + $1.size }
            plans.append((source, manifest))
        }

        var copied: Int64 = 0
        for plan in plans {
            try validateStorage()
            try Task.checkCancellation()
            let stage = parent.appendingPathComponent(".skiff-stage-\(UUID().uuidString)", isDirectory: true)
            try manager.createDirectory(at: stage, withIntermediateDirectories: false)
            let stagedItem = stage.appendingPathComponent(plan.source.lastPathComponent)
            let keepAttributes = supportsNativeExtendedAttributes(parent)
            var directories: [(source: URL, target: String)] = []
            do {
                for entry in plan.manifest.entries {
                    try validateStorage()
                    try Task.checkCancellation()
                    let source = entry.relativePath.isEmpty ? plan.source : plan.source.appendingPathComponent(entry.relativePath)
                    let target = entry.relativePath.isEmpty ? stagedItem : stagedItem.appendingPathComponent(entry.relativePath)
                    switch entry.kind {
                    case .directory:
                        try manager.createDirectory(at: target, withIntermediateDirectories: false)
                        if keepAttributes { try copyExtendedAttributes(source, to: target) }
                        directories.append((source, entry.relativePath))
                    case .file:
                        try copyFile(source, to: target, expectedSize: entry.size) { count in
                            copied += count
                            try progress(Update(phase: .copying, name: plan.source.lastPathComponent, copiedBytes: copied, totalBytes: total))
                        }
                        if keepAttributes { try copyExtendedAttributes(source, to: target) }
                        try copyPermissionsAndDates(source, to: target)
                    }
                }
                try Task.checkCancellation()
                try progress(Update(phase: .verifying, name: plan.source.lastPathComponent, copiedBytes: copied, totalBytes: total))
                try validateStorage()
                let currentSource = try TransferManifest.local(at: plan.source)
                guard currentSource == plan.manifest else {
                    throw BridgeError.message("The source changed during the copy. The incomplete copy was not published.")
                }
                let received = try TransferManifest.local(at: stagedItem)
                guard received == plan.manifest else {
                    throw BridgeError.message("Copy verification failed: \(plan.manifest.mismatch(comparedTo: received)).")
                }
                try Task.checkCancellation()
                try validateStorage()
                let published = parent.appendingPathComponent(plan.source.lastPathComponent)
                try publish(stagedItem, as: published)
                try manager.removeItem(at: stage)
                // Folder permissions and dates go on last, deepest first: adding children changes a
                // folder's date, and a read-only folder must not block copying or cleanup.
                for directory in directories.reversed() {
                    let target = directory.target.isEmpty ? published : published.appendingPathComponent(directory.target)
                    try copyPermissionsAndDates(directory.source, to: target)
                }
            } catch {
                if manager.fileExists(atPath: stage.path) {
                    do { try manager.removeItem(at: stage) }
                    catch let cleanup {
                        throw BridgeError.message("\(error.localizedDescription) Staging cleanup also failed: \(cleanup.localizedDescription)")
                    }
                }
                throw error
            }
        }
        try progress(Update(phase: .complete, name: "Copy complete", copiedBytes: copied, totalBytes: total))
    }

    private static func copyFile(_ source: URL, to destination: URL, expectedSize: Int64, progress: (Int64) throws -> Void) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let descriptor = destination.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o666) }
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? output.close() }
        var count: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let bytes = try input.read(upToCount: 1024 * 1024), !bytes.isEmpty else { break }
            count += Int64(bytes.count)
            guard count <= expectedSize else { throw BridgeError.message("The source grew during the copy.") }
            try output.write(contentsOf: bytes)
            try progress(Int64(bytes.count))
        }
        guard count == expectedSize else { throw BridgeError.message("The source size changed during the copy.") }
        try output.synchronize()
    }

    /// Copies preserve POSIX permission bits (e.g. executable scripts) and modification dates.
    /// Ownership, ACLs and file flags are not copied: they belong to the source account or volume.
    static func copyPermissionsAndDates(_ source: URL, to target: URL) throws {
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard chmod(target.path, info.st_mode & 0o777) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var times = [info.st_atimespec, info.st_mtimespec]
        guard utimensat(AT_FDCWD, target.path, &times, AT_SYMLINK_NOFOLLOW) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    /// Extended attributes (Finder tags, comments, resource forks) are kept only on volumes that
    /// store them natively; elsewhere macOS would add visible "._" sidecar files.
    static func supportsNativeExtendedAttributes(_ folder: URL) -> Bool {
        pathconf(folder.path, _PC_XATTR_SIZE_BITS) > 0
    }

    static func copyExtendedAttributes(_ source: URL, to target: URL) throws {
        let result = copyfile(source.path, target.path, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_NOFOLLOW))
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    private static func publish(_ source: URL, as destination: URL) throws {
        let result = source.path.withCString { from in
            destination.path.withCString { to in
                renameatx_np(AT_FDCWD, from, AT_FDCWD, to, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else {
            if errno == EEXIST { throw BridgeError.message("The destination appeared during the copy. Nothing was overwritten.") }
            if errno == ENOTSUP || errno == EINVAL { throw BridgeError.message("This destination does not support safe no-overwrite copies.") }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
