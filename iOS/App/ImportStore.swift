import Foundation
import Darwin
import CoreTransferable
import UniformTypeIdentifiers
import SkiffMobileCore

struct ImportedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            ImportedMedia(url: try ImportStore.copy(received.file))
        }
        FileRepresentation(importedContentType: .movie) { received in
            ImportedMedia(url: try ImportStore.copy(received.file))
        }
    }
}

enum ImportStore {
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var outbox: URL { documents.appendingPathComponent("Outbox", isDirectory: true) }
    static var received: URL { documents.appendingPathComponent("Received", isDirectory: true) }
    static var recovery: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Recovery", isDirectory: true)
    }

    static func prepare() throws {
        for folder in [outbox, received, recovery] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    static func copy(_ source: URL) throws -> URL {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let id = UUID().uuidString
        let folder = outbox.appendingPathComponent(".skiff-import-" + id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var coordinationError: NSError?
            var result: Result<URL, Error>?
            NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { available in
                result = Result {
                    let values = try available.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else {
                        throw PeerError.rejected("Select individual files, photos or videos. Folder import is not supported in this development build.")
                    }
                    let destination = folder.appendingPathComponent(source.lastPathComponent)
                    try FileManager.default.copyItem(at: available, to: destination)
                    return destination
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw PeerError.rejected("The selected file could not be imported.") }
            let staged = try result.get()
            let published = try publish(staged)
            try FileManager.default.removeItem(at: folder)
            return published
        } catch { try? FileManager.default.removeItem(at: folder); throw error }
    }

    /// Moves a staged import into the Outbox under its own name, adding " 2", " 3"… instead of overwriting.
    private static func publish(_ staged: URL) throws -> URL {
        let name = staged.deletingPathExtension().lastPathComponent, ext = staged.pathExtension
        for number in 1...999 {
            let candidate = outbox.appendingPathComponent((number == 1 ? name : "\(name) \(number)") + (ext.isEmpty ? "" : "." + ext))
            let result = staged.path.withCString { from in candidate.path.withCString { to in renameatx_np(AT_FDCWD, from, AT_FDCWD, to, UInt32(RENAME_EXCL)) } }
            if result == 0 { return candidate }
            guard errno == EEXIST else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        throw PeerError.rejected("Too many files named \(staged.lastPathComponent) in the Outbox.")
    }

    static func importedFiles() throws -> [URL] {
        guard let scan = FileManager.default.enumerator(at: outbox, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        return try scan.compactMap { item -> URL? in
            guard let url = item as? URL else { return nil }
            return try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true ? url : nil
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
