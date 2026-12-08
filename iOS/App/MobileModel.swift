import SwiftUI
import PhotosUI
import UIKit
import SkiffMobileCore

@MainActor
final class MobileModel: ObservableObject {
    @Published var link = ""
    @Published var info: PeerInfo?
    @Published var storage = ""
    @Published var path = ""
    @Published var entries: [PeerEntry] = []
    @Published var selection: Set<String> = []
    @Published var imports: [URL] = []
    @Published var selectedImports: Set<URL> = []
    @Published var received: [URL] = []
    @Published var busy = false
    @Published var status = "On Android, choose Receive files; on Mac or Windows, share a folder. Join the same Wi-Fi, then scan its Skiff QR or use a private pairing link."
    @Published var errorMessage: String?
    @Published var fraction: Double?
    @Published var speed: Double?
    /// Pairing links while this iPhone is sharing; the first is shown as the QR.
    @Published var shareLinks: [String] = []
    @Published var sharingStarting = false
    @Published var shareAllowsAdding = true
    private var host: MobileHost?
    private var peer: MobilePeer?
    private var work: Task<Void, Never>?
    private var generation = UUID()
    private var startedAt: TimeInterval = 0
    private var initialBytes: Int64?

    init() {
        do { try ImportStore.prepare(); try refreshLocal() }
        catch { errorMessage = error.localizedDescription; status = error.localizedDescription }
    }

    private func refreshLocal() throws {
        imports = try ImportStore.importedFiles()
        // Files you received, plus files another device sent to the top of this iPhone's share.
        received = try [ImportStore.received, ImportStore.documents].flatMap {
            try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        }
        .filter { (try $0.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Shares Skiff's folder (Outbox and Received) so another iPhone, Android phone or computer can connect.
    func startSharing() {
        guard host == nil, !sharingStarting else { return }
        sharingStarting = true; errorMessage = nil
        status = "Starting to share this iPhone..."
        let permissions = MobileHost.Permissions(read: true, write: shareAllowsAdding, delete: false)
        Task {
            defer { sharingStarting = false }
            do {
                let addresses = MobileHost.localAddresses()
                guard !addresses.isEmpty else { throw PeerError.rejected("Join Wi-Fi or turn on Personal Hotspot, then share again.") }
                let identity = try await Task.detached { try HostIdentity.loadOrCreate() }.value
                let started = try await MobileHost.start(sharing: ImportStore.documents, identity: identity, name: UIDevice.current.name, permissions: permissions) { [weak self] in
                    Task { @MainActor in try? self?.refreshLocal() }
                }
                host = started
                shareLinks = addresses.map { started.invitation(host: $0) }
                UIApplication.shared.isIdleTimerDisabled = true
                status = "Sharing this iPhone. On the other device, scan the QR. Keep Skiff open."
            } catch {
                errorMessage = error.localizedDescription; status = error.localizedDescription
            }
        }
    }

    func stopSharing(_ reason: String = "Stopped sharing. The pairing QR no longer works.") {
        guard let active = host else { return }
        active.stop(); host = nil; shareLinks = []
        if !busy { UIApplication.shared.isIdleTimerDisabled = false }
        status = reason
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; fraction = nil; speed = nil; errorMessage = nil
        startedAt = ProcessInfo.processInfo.systemUptime
        UIApplication.shared.isIdleTimerDisabled = true
        work = Task {
            defer { generation = UUID(); busy = false; work = nil; UIApplication.shared.isIdleTimerDisabled = self.host != nil }
            do { try await action(); try Task.checkCancellation() }
            catch is CancellationError { fraction = nil; status = "Cancelled. Originals were kept. Retry the same transfer to resume." }
            catch { fraction = nil; errorMessage = error.localizedDescription; status = error.localizedDescription }
            do { try refreshLocal() }
            catch { errorMessage = "\(errorMessage ?? status) Local files could not refresh: \(error.localizedDescription)" }
        }
    }

    func connect(_ scanned: String? = nil) {
        let value = scanned ?? link
        run {
            self.status = "Checking the paired device's certificate..."
            let candidate = MobilePeer(invitation: try PeerInvitation(link: value), recoveryDirectory: ImportStore.recovery)
            let info = try await candidate.info()
            guard let first = info.storages.first else { throw PeerError.unsupported }
            let entries = try await candidate.list(first.path)
            self.peer?.close(); self.peer = candidate
            self.info = info; self.storage = first.path; self.path = first.path
            self.entries = entries; self.selection = []; self.link = ""
            self.status = "Connected to \(info.name). Files stay on the local network."
        }
    }

    func disconnect() {
        guard !busy else { return }
        generation = UUID(); peer?.close(); peer = nil; info = nil
        entries = []; selection = []; link = ""; fraction = nil
        status = "Disconnected. Imported and received files were kept."
    }

    func browse(_ target: String, root: String? = nil) {
        guard let peer else { return }
        let allowed = root ?? storage
        guard target == allowed || target.hasPrefix(allowed + "/") else { return }
        run {
            self.status = "Loading folder..."
            let entries = try await peer.list(target)
            self.entries = entries; self.path = target; self.storage = allowed; self.selection = []
            self.status = "\(entries.count) items in \(target)"
        }
    }

    private func reporter() -> @Sendable (PeerProgress) -> Void {
        let id = UUID(); generation = id
        initialBytes = nil
        return { [weak self] update in
            guard let self else { return }
            Task { @MainActor in
                guard self.generation == id else { return }
                self.fraction = update.fraction
                switch update.phase {
                case .preparing: self.status = "Preparing and hashing..."
                case .copying:
                    self.status = "Copying over local Wi-Fi..."
                    let now = ProcessInfo.processInfo.systemUptime
                    if self.initialBytes == nil {
                        self.initialBytes = update.copied; self.startedAt = now; self.speed = nil
                    } else if let initial = self.initialBytes, now - self.startedAt >= 0.1 {
                        self.speed = Double(max(0, update.copied - initial)) / (now - self.startedAt) / 1_000_000
                    }
                case .verifying: self.status = "Verifying SHA-256..."
                case .complete: break
                }
            }
        }
    }

    func receiveSelected() {
        guard let peer else { return }
        let files = entries.filter { !$0.directory && selection.contains($0.path) }
        guard !files.isEmpty else { return }
        run {
            for file in files {
                try Task.checkCancellation()
                _ = try await peer.receive(path: file.path, into: ImportStore.received, progress: self.reporter())
            }
            self.generation = UUID(); self.fraction = 1; self.selection = []
            self.status = "Received \(files.count) file(s) - SHA-256 verified. Source originals were kept."
        }
    }

    func sendSelected() {
        guard let peer, info?.allowsUploads == true else { return }
        let files = imports.filter { selectedImports.contains($0) }
        let target = path
        guard !files.isEmpty else { return }
        run {
            for file in files {
                try Task.checkCancellation()
                try await peer.send(file: file, to: target, progress: self.reporter())
            }
            self.entries = try await peer.list(target)
            self.generation = UUID(); self.fraction = 1; self.selectedImports = []
            self.status = "Sent \(files.count) file(s) - SHA-256 verified. iPhone originals were kept."
        }
    }

    func importFiles(_ urls: [URL]) {
        run {
            self.status = "Importing selected files. Originals will stay where they are..."
            for url in urls {
                try Task.checkCancellation()
                let imported = try await Task.detached { try ImportStore.copy(url) }.value
                try Task.checkCancellation()
                self.selectedImports.insert(imported)
            }
            self.status = "Files ready to send. Choose the paired device’s destination folder in Receive, then send from the Send tab."
        }
    }

    func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        run {
            self.status = "Preparing selected photos/videos. iCloud originals may need to download first..."
            for item in items {
                try Task.checkCancellation()
                guard let imported = try await item.loadTransferable(type: ImportedMedia.self) else {
                    throw PeerError.rejected("This photo or video could not be imported.")
                }
                try Task.checkCancellation()
                self.selectedImports.insert(imported.url)
            }
            self.status = "Photos/videos ready to send. Originals were kept."
        }
    }

    func cancel() { generation = UUID(); work?.cancel(); status = "Cancelling..." }
}
