import Foundation
import CoreTransferable
import UniformTypeIdentifiers
import PhoneBridgeMobileCore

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
        let folder = outbox.appendingPathComponent(".phonebridge-import-" + id, isDirectory: true)
        let published = outbox.appendingPathComponent(id, isDirectory: true)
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
            try FileManager.default.moveItem(at: folder, to: published)
            return published.appendingPathComponent(staged.lastPathComponent)
        } catch { try FileManager.default.removeItem(at: folder); throw error }
    }

    static func importedFiles() throws -> [URL] {
        guard let scan = FileManager.default.enumerator(at: outbox, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        return try scan.compactMap { item -> URL? in
            guard let url = item as? URL else { return nil }
            return try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true ? url : nil
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
