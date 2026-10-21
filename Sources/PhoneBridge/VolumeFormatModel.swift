import AppKit
import Combine

@MainActor
final class WorkspaceActivity: ObservableObject {
    static let shared = WorkspaceActivity()
    @Published var formatting = false
    @MainActor private final class Entry {
        weak var workspace: WorkspaceModel?
        weak var local: LocalCopyModel?
        weak var phone: BridgeModel?
        weak var sharing: ComputerSharingModel?
        init(_ workspace: WorkspaceModel) {
            self.workspace = workspace; local = workspace.local; phone = workspace.phone; sharing = workspace.sharing
        }
        var alive: Bool { workspace != nil || local != nil || phone != nil || sharing != nil }
        var hasWork: Bool {
            local?.busy == true || phone?.busy == true || phone?.queuedJobs.isEmpty == false ||
                workspace?.administrativeBusy == true || sharing?.isSharing == true
        }
    }
    private var entries: [Entry] = []
    func register(_ workspace: WorkspaceModel) { entries.removeAll { !$0.alive }; entries.append(Entry(workspace)) }
    var hasTransfersOrSharing: Bool {
        entries.removeAll { !$0.alive }
        return entries.contains { $0.hasWork }
    }
    func finishFormatting(_ target: FormatVolume) {
        for entry in entries { entry.workspace?.invalidateFormattedPanes(target) }
        formatting = false
    }
}

@MainActor
final class VolumeFormatModel: ObservableObject {
    static let shared = VolumeFormatModel(service: .live)
    @Published var volumes: [FormatVolume] = []
    @Published var busy = false
    @Published var message = "Formatting is never automatic. Back up all files first."
    @Published var errorMessage: String?
    private let service: VolumeFormatService
    private var refreshing = false
    private var generation = UUID()

    init(service: VolumeFormatService) { self.service = service }

    func refresh() async {
        guard !busy, !refreshing else { return }
        refreshing = true
        let ticket = generation
        defer { refreshing = false }
        do {
            let found = try await service.eligibleVolumes()
            if generation == ticket && !busy { volumes = found }
        } catch {
            if generation == ticket && !busy {
                volumes = []
                if errorMessage == nil { message = "Drive tools inventory unavailable: \(error.localizedDescription)" }
            }
        }
    }

    func start(_ request: VolumeFormatRequest) -> Bool {
        guard !busy, !WorkspaceActivity.shared.formatting, !WorkspaceActivity.shared.hasTransfersOrSharing else {
            errorMessage = "Finish or clear all copies and stop computer sharing before formatting."
            return false
        }
        generation = UUID(); busy = true; WorkspaceActivity.shared.formatting = true; errorMessage = nil
        message = "Formatting \(request.volume.name). Do not unplug the drive or quit PhoneBridge."
        Task {
            do {
                try await service.format(request)
                message = "Format verified. Select the newly named volume again before copying."
            } catch {
                message = error.localizedDescription; errorMessage = message
            }
            busy = false; WorkspaceActivity.shared.finishFormatting(request.volume)
            await refresh()
        }
        return true
    }
}

@MainActor
final class PhoneBridgeApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard WorkspaceActivity.shared.formatting else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A volume format is in progress"
        alert.informativeText = "Keep PhoneBridge open and leave the drive connected until formatting finishes."
        alert.addButton(withTitle: "Keep app open")
        alert.runModal()
        return .terminateCancel
    }
}
