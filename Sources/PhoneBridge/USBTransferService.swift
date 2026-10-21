import Foundation
import Darwin

@MainActor
struct USBTransferService {
    typealias Executor = (_ arguments: [String], _ reportProgress: Bool) async throws -> String
    typealias MaintenanceExecutor = (_ arguments: [String]) async throws -> String

    let serial: String
    let execute: Executor
    let maintenanceExecute: MaintenanceExecutor
    let checkCancellation: () throws -> Void

    func download(remotePath: String, into parent: URL) async throws -> String {
        let name = (remotePath as NSString).lastPathComponent
        try validateTransferName(name)
        let destination = parent.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw BridgeError.message("‘\(name)’ already exists in the destination. Choose a different folder to avoid overwriting it.")
        }

        let expected = try await remoteManifest(at: remotePath, rootName: name)
        try checkCancellation()
        let stageContainer = parent.appendingPathComponent(".phonebridge-stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stageContainer, withIntermediateDirectories: false)
        let stagedItem = stageContainer.appendingPathComponent(name)
        do {
            let output = try await execute(["-s", serial, "pull", "-a", remotePath, stageContainer.path], true)
            try checkCancellation()
            guard FileManager.default.fileExists(atPath: stagedItem.path) else {
                throw BridgeError.message("ADB completed without creating the staged destination.")
            }
            let copied = try await localManifest(at: stagedItem)
            let sourceAfterCopy = try await remoteManifest(at: remotePath, rootName: name)
            guard expected == copied, expected == sourceAfterCopy else {
                throw BridgeError.message("USB verification failed because the source changed or the copied data did not match.")
            }
            try checkCancellation()
            try publishLocal(stagedItem, as: destination)
            try FileManager.default.removeItem(at: stageContainer)
            return output
        } catch {
            let cleanupError = cleanupLocal(stageContainer)
            throw combined(error, cleanupError: cleanupError)
        }
    }

    func upload(localURL: URL, into remoteParent: String) async throws -> String {
        let name = localURL.lastPathComponent
        try validateTransferName(name)
        let expected = try await localManifest(at: localURL)
        try checkCancellation()

        let separator = remoteParent.hasSuffix("/") ? "" : "/"
        let destination = remoteParent + separator + name
        let stageContainer = remoteParent + separator + ".phonebridge-stage-\(UUID().uuidString)"
        let stagedItem = stageContainer + "/" + name
        let prepare = """
        parent=\(shellQuote(remoteParent)); final=\(shellQuote(destination)); stage=\(shellQuote(stageContainer)); [ -d "$parent" ] && [ -w "$parent" ] || { echo 'USB destination is unavailable or read only.' >&2; exit 71; }; [ ! -e "$final" ] || { echo '\(name.replacingOccurrences(of: "'", with: "")) already exists on the phone.' >&2; exit 72; }; mkdir -- "$stage"
        """
        _ = try await execute(["-s", serial, "shell", prepare], false)
        do {
            let output = try await execute(["-s", serial, "push", localURL.path, stageContainer + "/"], true)
            try checkCancellation()
            try await removeRemoteAppleDoubleFiles(beneath: stagedItem)
            try await createRemoteDirectories(from: expected, beneath: stagedItem)
            let sourceAfterCopy = try await localManifest(at: localURL)
            let copied = try await remoteManifest(at: stagedItem, rootName: name)
            guard expected == sourceAfterCopy else {
                throw BridgeError.message("USB verification failed because the local source changed during the upload.")
            }
            guard expected == copied else {
                throw BridgeError.message("USB verification failed: \(expected.mismatch(comparedTo: copied)).")
            }
            try checkCancellation()
            let publish = """
            stage=\(shellQuote(stagedItem)); final=\(shellQuote(destination)); container=\(shellQuote(stageContainer)); [ -e "$stage" ] || { echo 'The staged USB upload is missing.' >&2; exit 73; }; [ ! -e "$final" ] || { echo 'The destination appeared before publication; nothing was overwritten.' >&2; exit 74; }; mv -n -- "$stage" "$final"; [ ! -e "$stage" ] && [ -e "$final" ] || { echo 'Android could not publish the upload without overwriting.' >&2; exit 75; }; rmdir -- "$container"
            """
            _ = try await execute(["-s", serial, "shell", publish], false)
            let published = try await remoteManifest(at: destination, rootName: name)
            guard expected == published else {
                throw BridgeError.message("The published USB upload did not pass its final verification.")
            }
            return output
        } catch {
            let cleanupError = await cleanupRemote(stageContainer)
            throw combined(error, cleanupError: cleanupError)
        }
    }

    private func localManifest(at url: URL) async throws -> TransferManifest {
        try await Task.detached(priority: .userInitiated) {
            try TransferManifest.local(at: url)
        }.value
    }

    private func remoteManifest(at path: String, rootName: String) async throws -> TransferManifest {
        let script = try TransferManifest.remoteScript(for: path)
        let output = try await execute(["-s", serial, "shell", script], false)
        return try TransferManifest.parseRemote(output, rootName: rootName)
    }

    private func createRemoteDirectories(from manifest: TransferManifest, beneath root: String) async throws {
        let directories = manifest.entries.filter { $0.kind == .directory }
        guard !directories.isEmpty else { return }
        var command = "set -e; "
        for entry in directories {
            let path = entry.relativePath.isEmpty ? root : root + "/" + entry.relativePath
            let fragment = "mkdir -p -- \(shellQuote(path)); "
            if command.utf8.count + fragment.utf8.count > 24 * 1024 {
                _ = try await execute(["-s", serial, "shell", command], false)
                command = "set -e; "
            }
            command += fragment
        }
        if command != "set -e; " {
            _ = try await execute(["-s", serial, "shell", command], false)
        }
    }

    private func removeRemoteAppleDoubleFiles(beneath root: String) async throws {
        let script = """
        root=\(shellQuote(root)); [ -e "$root" ] || exit 0; find "$root" -type f -name '._*' -print0 | while IFS= read -r -d '' item; do [ "$item" = "$root" ] && continue; magic="$(od -An -tx1 -N4 -- "$item" | tr -d '[:space:]')" || exit 76; [ "$magic" != 00051607 ] || rm -- "$item" || exit 76; done
        """
        _ = try await execute(["-s", serial, "shell", script], false)
    }

    private func publishLocal(_ staged: URL, as destination: URL) throws {
        let result = staged.path.withCString { source in
            destination.path.withCString { target in
                renameatx_np(AT_FDCWD, source, AT_FDCWD, target, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else {
            if errno == EEXIST {
                throw BridgeError.message("‘\(destination.lastPathComponent)’ appeared in the destination; nothing was overwritten.")
            }
            if errno == ENOTSUP || errno == EINVAL {
                throw BridgeError.message("This destination does not support safe no-overwrite publication.")
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private func cleanupLocal(_ stageContainer: URL) -> Error? {
        guard FileManager.default.fileExists(atPath: stageContainer.path) else { return nil }
        do {
            try FileManager.default.removeItem(at: stageContainer)
            return nil
        } catch {
            return BridgeError.message("Could not remove USB staging folder \(stageContainer.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private func cleanupRemote(_ stageContainer: String) async -> Error? {
        do {
            _ = try await maintenanceExecute([
                "-s", serial, "shell",
                "rm -rf -- \(shellQuote(stageContainer)); [ ! -e \(shellQuote(stageContainer)) ]"
            ])
            return nil
        } catch {
            return BridgeError.message("Could not remove the phone’s USB staging folder: \(error.localizedDescription)")
        }
    }

    private func combined(_ error: Error, cleanupError: Error?) -> Error {
        guard let cleanupError else { return error }
        return BridgeError.message("\(error.localizedDescription) Cleanup also failed: \(cleanupError.localizedDescription)")
    }

    private func validateTransferName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.contains("\t"), !name.contains("\n"), !name.contains("\r") else {
            throw BridgeError.message("USB transfer does not support this file name.")
        }
    }
}
