import Foundation
import AppKit
import Combine

@MainActor
final class LocalCopyModel: ObservableObject {
    @Published var leftFolder: URL
    @Published var rightFolder: URL
    @Published var leftFiles: [PhoneFile] = []
    @Published var rightFiles: [PhoneFile] = []
    @Published var leftSelection: Set<String> = [] {
        didSet { if oldValue != leftSelection { leftAnchor = nil; updateSelectionSize(left: true) } }
    }
    @Published var rightSelection: Set<String> = [] {
        didSet { if oldValue != rightSelection { rightAnchor = nil; updateSelectionSize(left: false) } }
    }
    @Published var leftGrid: Bool {
        didSet { preferences.set(leftGrid, forKey: "localCopyLeftGridView") }
    }
    @Published var rightGrid: Bool {
        didSet { preferences.set(rightGrid, forKey: "localCopyRightGridView") }
    }
    @Published var leftError: String?
    @Published var rightError: String?
    @Published var mountedVolumes: [URL] = []
    @Published var busy = false
    @Published var status = "Choose a folder on each side, select files, then copy across. Originals stay where they are."
    @Published var errorMessage: String?
    @Published var progress: Double?
    @Published var speedMBps: Double?
    @Published var transferComplete = false
    @Published var leftSelectionSize = "Select items to see size"
    @Published var rightSelectionSize = "Select items to see size"
    private var leftSizeTask: Task<Void, Never>?
    private var rightSizeTask: Task<Void, Never>?
    private var leftSizeID = UUID()
    private var rightSizeID = UUID()
    private var worker: Task<Void, Error>?
    private var activeID: UUID?
    private var startedAt: TimeInterval = 0
    private let preferences: UserDefaults
    private var leftAnchor: String?
    private var rightAnchor: String?

    init(leftFolder: URL? = nil, rightFolder: URL? = nil, preferences: UserDefaults = .standard) {
        self.preferences = preferences
        leftGrid = preferences.bool(forKey: "localCopyLeftGridView")
        rightGrid = preferences.bool(forKey: "localCopyRightGridView")
        let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let volumes = Self.externalVolumes()
        self.leftFolder = leftFolder ?? preferences.string(forKey: "localCopyLeftFolder").map { URL(fileURLWithPath: $0) } ?? downloads
        self.rightFolder = rightFolder ?? preferences.string(forKey: "localCopyRightFolder").map { URL(fileURLWithPath: $0) } ?? volumes.first ?? downloads
        mountedVolumes = volumes
        refresh(left: true)
        refresh(left: false)
    }

    func refreshVolumes() { mountedVolumes = Self.externalVolumes() }

    private static func externalVolumes() -> [URL] {
        let keys: Set<URLResourceKey> = [.volumeIsInternalKey, .volumeIsLocalKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? [])
            .filter { url in
                guard let values = try? url.resourceValues(forKeys: keys) else { return false }
                return values.volumeIsInternal == false && values.volumeIsLocal == true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func refresh(left: Bool) {
        let folder = left ? leftFolder : rightFolder
        do {
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
                .filter { $0.lastPathComponent != ".DS_Store" && !$0.lastPathComponent.hasPrefix(".phonebridge-stage-") }
                .map { PhoneFile(path: $0.path, isDirectory: (try $0.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true) }
                .sorted { $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if left {
                leftFiles = files; leftSelection.formIntersection(Set(files.map(\.path))); leftError = nil
            } else {
                rightFiles = files; rightSelection.formIntersection(Set(files.map(\.path))); rightError = nil
            }
        } catch {
            let message = "Folder unavailable: \(error.localizedDescription) Reconnect the drive or choose another folder."
            if left { leftFiles = []; leftSelection = []; leftError = message }
            else { rightFiles = []; rightSelection = []; rightError = message }
        }
        // Contents can change without the selection changing, so always recalculate.
        updateSelectionSize(left: left)
    }

    func updateSelectionSize(left: Bool) {
        let selected = left ? leftSelection : rightSelection
        let entries = (left ? leftFiles : rightFiles).filter { selected.contains($0.path) }
        let id = UUID()
        if left {
            leftSizeTask?.cancel(); leftSizeID = id
            leftSelectionSize = entries.isEmpty ? "Select items to see size" : "Calculating size…"
        } else {
            rightSizeTask?.cancel(); rightSizeID = id
            rightSelectionSize = entries.isEmpty ? "Select items to see size" : "Calculating size…"
        }
        guard !entries.isEmpty else { return }
        let task = Task { [weak self] in
            do {
                let calculation = Task.detached(priority: .utility) { () throws -> Double in
                    var total: Double = 0
                    for entry in entries {
                        try Task.checkCancellation()
                        total += try localTransferBytes(URL(fileURLWithPath: entry.path))
                    }
                    return total
                }
                let total = try await withTaskCancellationHandler(operation: { try await calculation.value }, onCancel: { calculation.cancel() })
                try Task.checkCancellation()
                guard let self, (left ? self.leftSizeID : self.rightSizeID) == id else { return }
                let formatter = ByteCountFormatter()
                formatter.countStyle = .file
                let size = total == 0 ? "0 bytes" : formatter.string(fromByteCount: Int64(min(total, Double(Int64.max - 1024))))
                let label = entries.count == 1 ? entries[0].name : "\(entries.count) selected · Total"
                if left { self.leftSelectionSize = label + " · " + size }
                else { self.rightSelectionSize = label + " · " + size }
            } catch {
                guard !Task.isCancelled, let self, (left ? self.leftSizeID : self.rightSizeID) == id else { return }
                if left { self.leftSelectionSize = "Size unavailable · Could not read every item" }
                else { self.rightSelectionSize = "Size unavailable · Could not read every item" }
            }
        }
        if left { leftSizeTask = task } else { rightSizeTask = task }
    }

    func navigate(_ folder: URL, left: Bool) {
        guard !busy else { return }
        if left { leftFolder = folder; leftSelection = [] }
        else { rightFolder = folder; rightSelection = [] }
        preferences.set(folder.path, forKey: left ? "localCopyLeftFolder" : "localCopyRightFolder")
        refresh(left: left)
    }

    func chooseFolder(left: Bool) {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = left ? leftFolder : rightFolder
        panel.prompt = "Use this folder"
        if panel.runModal() == .OK, let folder = panel.url { navigate(folder, left: left) }
    }

    func selectGridItem(_ item: PhoneFile, left: Bool, extending: Bool = false, toggling: Bool = false) {
        guard !busy else { return }
        let files = left ? leftFiles : rightFiles
        guard files.contains(item) else { return }
        var selection = left ? leftSelection : rightSelection
        let anchor = (left ? leftAnchor : rightAnchor) ?? files.first(where: { selection.contains($0.path) })?.path
        let nextAnchor: String
        if extending, let anchor,
           let start = files.firstIndex(where: { $0.path == anchor }),
           let end = files.firstIndex(of: item) {
            let range = Set(files[min(start, end)...max(start, end)].map(\.path))
            selection = toggling ? selection.union(range) : range
            nextAnchor = anchor
        } else {
            if toggling {
                if selection.contains(item.path) { selection.remove(item.path) }
                else { selection.insert(item.path) }
            } else { selection = [item.path] }
            nextAnchor = item.path
        }
        if left { leftSelection = selection; leftAnchor = nextAnchor }
        else { rightSelection = selection; rightAnchor = nextAnchor }
    }

    func copySelected(fromLeft: Bool, validateStorage: @escaping @Sendable () throws -> Void = {}) {
        guard !busy else { return }
        let selected = fromLeft ? leftSelection : rightSelection
        let sources = (fromLeft ? leftFiles : rightFiles).filter { selected.contains($0.path) }.map { URL(fileURLWithPath: $0.path) }
        guard !sources.isEmpty else { return }
        let target = fromLeft ? rightFolder : leftFolder
        copyItems(sources, into: target, validateStorage: validateStorage)
    }

    func copyItems(_ sources: [URL], into target: URL, validateStorage: @escaping @Sendable () throws -> Void = {}) {
        guard !busy, !sources.isEmpty else { return }
        let id = UUID()
        activeID = id
        busy = true; transferComplete = false; errorMessage = nil; progress = nil; speedMBps = nil
        status = "Scanning selected files..."
        startedAt = ProcessInfo.processInfo.systemUptime
        let report: @Sendable (LocalCopyService.Update) throws -> Void = { [weak self] update in
            guard let self else { return }
            Task { @MainActor in
                guard self.activeID == id else { return }
                self.receive(update)
            }
        }
        let task = Task.detached(priority: .userInitiated) {
            try LocalCopyService.copy(sources: sources, into: target, validateStorage: validateStorage, progress: report)
        }
        worker = task
        Task {
            do {
                try await task.value
                progress = 1; transferComplete = true
                status = "Copy complete - SHA-256 verified. Originals were kept."
            } catch is CancellationError {
                progress = nil
                status = "Copy cancelled. Originals and already verified items were kept. Staging is cleaned where storage remains available."
            } catch {
                progress = nil
                status = error.localizedDescription
                errorMessage = status
            }
            activeID = nil; worker = nil; busy = false
            refresh(left: true); refresh(left: false)
        }
    }

    private func receive(_ update: LocalCopyService.Update) {
        progress = update.fraction
        switch update.phase {
        case .preparing: status = "Scanning: \(update.name)"
        case .copying:
            status = "Copying: \(update.name)"
            let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
            if elapsed > 0 { speedMBps = Double(update.copiedBytes) / elapsed / 1_000_000 }
        case .verifying: status = "Verifying SHA-256: \(update.name)"
        case .complete: break
        }
    }

    func cancel() {
        guard busy else { return }
        worker?.cancel()
        status = "Cancelling..."
    }
}
