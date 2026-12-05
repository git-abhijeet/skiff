import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Darwin

@MainActor final class BridgeModel: ObservableObject {
    @Published var peerIsComputer = false
    @Published var verifiedWireless = false
    @Published var peerCanWrite = true
    @Published var peerCanDelete = true
    @Published var phones: [Phone] = []
    @Published var connectionMode = "USB"
    @Published var pairingLink = ""
    private var wirelessPairing: WirelessPairing?
    private var activeLocalMount: MountBinding?
    func selectUSBDevice(_ id: String) {
        guard !busy, queuedJobs.isEmpty else { return }
        wirelessPairing = nil; peerIsComputer = false; verifiedWireless = false
        peerCanWrite = true; peerCanDelete = true; connectionMode = "USB"; serial = id
        files = []; selection = []; browseError = nil; storages = [.internalStorage]; selectedStorage = "/sdcard"
        connect(allowAutomaticSelection: false)
    }
    func useUSB() {
        guard !busy, queuedJobs.isEmpty else { return }
        wirelessPairing = nil; peerIsComputer = false; verifiedWireless = false; peerCanWrite = true; peerCanDelete = true; connectionMode = "USB"; serial = ""; connect()
    }
    func pairWireless(_ link: String) {
        guard !busy, queuedJobs.isEmpty else { fail(BridgeError.message("Finish or clear the transfer queue before changing connections.")); return }
        do {
            wirelessPairing = try WirelessPairing(link: link)
            files = []; selection = []; browseError = nil
            connectionMode = "Network"; serial = ""; pairingLink = ""; connect()
        } catch { fail(error) }
    }
    @Published var serial = ""
    @Published var files: [PhoneFile] = []
    @Published var selection: Set<String> = [] { didSet { if oldValue != selection { updateSelectionSize(phone: true) } } }
    @Published var localFiles: [PhoneFile] = []
    @Published var localSelection: Set<String> = [] { didSet { if oldValue != localSelection { updateSelectionSize(phone: false) } } }
    @Published var remotePath = "/sdcard"
    @Published var storages: [PhoneStorage] = [.internalStorage]
    @Published var selectedStorage = "/sdcard"
    var storageRoot: String { storages.first(where: { $0.id == selectedStorage })?.id ?? "/sdcard" }
    var storageName: String { storages.first(where: { $0.id == selectedStorage })?.name ?? "Internal storage" }
    var remoteDisplayPath: String {
        let relative = remotePath.hasPrefix(storageRoot) ? String(remotePath.dropFirst(storageRoot.count)) : remotePath
        return storageName + (relative.isEmpty ? "" : " · " + relative)
    }
    @Published var destination = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Skiff")
    @Published var busy = false
    @Published var transferring = false
    @Published var status = "Connect your phone by USB, enable USB debugging, then click Connect."
    @Published var activity = ""
    @Published var progress: Double? = nil
    @Published var speedMBps: Double?
    @Published var speedIsAverage = false
    private var itemBytes: Double?
    private var speedMeter: LiveTransferSpeed?
    @Published var transferName = ""
    @Published var transferItem = 0
    @Published var transferCount = 0
    @Published var transferComplete = false
    @Published var errorMessage: String?
    @Published var queuedJobs: [TransferJob] = []
    @Published var queuePaused = false
    @Published var browsingPhone = false
    @Published var browseError: String?
    @Published var phoneSelectionSize = "Select items to see size"
    @Published var macSelectionSize = "Select items to see size"
    private var phoneSizeTask: Task<Void, Never>?
    private var macSizeTask: Task<Void, Never>?
    private var phoneSizeRunner: CommandRunner?
    private var phoneSizeID = UUID()
    private var macSizeID = UUID()
    private var navigationID: UUID?
    private var listingRevision = 0
    var canAddTransfer: Bool { !busy || (transferring && !batchCancelled) }
    private let runner = CommandRunner()
    private var batchCancelled = false
    private var progressParser = TransferProgressParser()
    private var activeReport: UUID?
    private let verifyUSBTransfers: Bool
    init(verifyUSBTransfers: Bool = true) {
        self.verifyUSBTransfers = verifyUSBTransfers
        if let saved = UserDefaults.standard.string(forKey: "macFolder") { destination = URL(fileURLWithPath: saved) }
        refreshLocal()
    }

    func refreshLocal(preservingSelection: Bool = false) {
        do {
            // Android folders can start with a dot; show them after copying too.
            let urls = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: [.isDirectoryKey], options: [])
                .filter { $0.lastPathComponent != ".DS_Store" && !$0.lastPathComponent.hasPrefix(".skiff-stage-") }
            localFiles = urls.map { PhoneFile(path: $0.path, isDirectory: (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true) }
                .sorted { a, b in a.isDirectory != b.isDirectory ? a.isDirectory : a.name.localizedStandardCompare(b.name) == .orderedAscending }
            if preservingSelection { localSelection.formIntersection(Set(localFiles.map(\.path))) } else { localSelection = [] }
        } catch { localFiles = []; localSelection = [] }
    }

    func updateSelectionSize(phone: Bool) {
        let selected = phone ? selection : localSelection
        let entries = (phone ? files : localFiles).filter { selected.contains($0.path) }
        let id = UUID()
        if phone {
            phoneSizeTask?.cancel(); phoneSizeRunner?.cancel(); phoneSizeID = id
            phoneSelectionSize = entries.isEmpty ? "Select items to see size" : "Calculating size…"
        } else {
            macSizeTask?.cancel(); macSizeID = id
            macSelectionSize = entries.isEmpty ? "Select items to see size" : "Calculating size…"
        }
        guard !entries.isEmpty else { return }
        let device = serial
        let executable = adb
        let sizeRunner = CommandRunner()
        if phone { phoneSizeRunner = sizeRunner }
        let task = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
                let calculation = Task.detached(priority: .utility) { () throws -> Double in
                    var total: Double = 0
                    for entry in entries {
                        try Task.checkCancellation()
                        if phone {
                            guard !device.isEmpty else { throw BridgeError.message("Phone not connected") }
                            let command = entry.isDirectory
                                ? "find \(shellQuote(entry.path)) -type f -exec stat -c %s {} +"
                                : "stat -c %s \(shellQuote(entry.path))"
                            let output = try sizeRunner.run(executable, ["-s", device, "shell", command])
                            let rows = output.split(whereSeparator: \.isWhitespace)
                            let sizes = rows.compactMap { Double($0) }
                            guard sizes.count == rows.count, (entry.isDirectory || !sizes.isEmpty), sizes.allSatisfy({ $0 >= 0 && $0.isFinite }) else {
                                throw BridgeError.message("Could not read the complete size")
                            }
                            total += sizes.reduce(0, +)
                        } else { total += try localTransferBytes(URL(fileURLWithPath: entry.path)) }
                    }
                    return total
                }
                let total = try await withTaskCancellationHandler(operation: { try await calculation.value }, onCancel: { calculation.cancel(); if phone { sizeRunner.cancel() } })
                try Task.checkCancellation()
                guard let self, (phone ? self.phoneSizeID : self.macSizeID) == id, !phone || self.serial == device else { return }
                let formatter = ByteCountFormatter()
                formatter.countStyle = .file
                let size = total == 0 ? "0 bytes" : formatter.string(fromByteCount: Int64(min(total, Double(Int64.max - 1024))))
                let label = entries.count == 1 ? entries[0].name : "\(entries.count) selected · Total"
                if phone { self.phoneSelectionSize = label + " · " + size }
                else { self.macSelectionSize = label + " · " + size }
            } catch {
                guard !Task.isCancelled, let self, (phone ? self.phoneSizeID : self.macSizeID) == id else { return }
                if phone { self.phoneSelectionSize = "Size unavailable · Could not read every item" }
                else { self.macSelectionSize = "Size unavailable · Could not read every item" }
            }
        }
        if phone { phoneSizeTask = task } else { macSizeTask = task }
    }

    func navigateLocal(_ url: URL) {
        guard canAddTransfer else { return }
        destination = url
        UserDefaults.standard.set(url.path, forKey: "macFolder")
        refreshLocal()
    }

    func dragProvider(_ entry: PhoneFile, phone: Bool) -> NSItemProvider {
        let selected = phone ? selection : localSelection
        let entries = phone ? files : localFiles
        let paths = selected.contains(entry.path) ? entries.filter { selected.contains($0.path) }.map(\.path) : [entry.path]
        let payload = DragFiles(device: phone ? serial : "", paths: paths)
        let data = try! JSONEncoder().encode(payload)
        let provider = NSItemProvider()
        provider.suggestedName = entry.name
        provider.registerDataRepresentation(forTypeIdentifier: (phone ? phoneDragType : macDragType).identifier, visibility: .ownProcess) { completion in completion(data, nil); return nil }
        return provider
    }

    func acceptPhoneDrop(_ providers: [NSItemProvider], into folder: URL) -> Bool {
        guard canAddTransfer, !serial.isEmpty, let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(phoneDragType.identifier) }) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: phoneDragType.identifier) { data, _ in
            guard let data, let payload = try? JSONDecoder().decode(DragFiles.self, from: data) else { return }
            Task { @MainActor [weak self] in
                guard let self, payload.device == self.serial else { return }
                let selected = self.files.filter { payload.paths.contains($0.path) }
                guard selected.count == payload.paths.count else { return }
                self.download(entries: selected, into: folder)
            }
        }
        return true
    }

    func acceptMacDrop(_ providers: [NSItemProvider], into folder: String) -> Bool {
        guard canAddTransfer, !serial.isEmpty, wirelessPairing == nil || peerCanWrite else { return false }
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(macDragType.identifier) }) {
            provider.loadDataRepresentation(forTypeIdentifier: macDragType.identifier) { data, _ in
                guard let data, let payload = try? JSONDecoder().decode(DragFiles.self, from: data) else { return }
                Task { @MainActor [weak self] in self?.upload(urls: payload.paths.map { URL(fileURLWithPath: $0) }, into: folder) }
            }
            return true
        }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        Task {
            var urls: [URL] = []
            for provider in fileProviders {
                let url: URL? = await withCheckedContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                        continuation.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                    }
                }
                if let url, url.isFileURL { urls.append(url) }
            }
            if urls.count == fileProviders.count { upload(urls: urls, into: folder) }
        }
        return true
    }
    var adb: String {
        if let wirelessPairing { return wirelessPairing.executable }
        return Self.usbExecutable
    }
    static var usbExecutable: String {
        if let override = ProcessInfo.processInfo.environment["SKIFF_ADB"] { return override }
        return Bundle.main.resourceURL?.appendingPathComponent("platform-tools/adb").path ?? "/usr/bin/false"
    }

    func log(_ text: String) {
        let clean = text.replacingOccurrences(of: "\u{001B}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "\n")
        activity += clean + "\n"
        if activity.count > 18000 { activity = String(activity.suffix(18000)) }
    }

    func execute(_ args: [String], report: Bool = false, browsing: Bool = false) async throws -> String {
        // Browser reads must not replace the process tracked for transfer cancellation.
        let runner = browsing ? CommandRunner() : self.runner
        let executable = adb
        var speedTask: Task<Void, Never>?
        var callback: (@Sendable (String) -> Void)? = nil
        let reportID = UUID()
        if report {
            activeReport = reportID
            progressParser = TransferProgressParser()
            speedMeter = itemBytes.flatMap { $0 > 0 ? LiveTransferSpeed(totalBytes: $0, startedAt: ProcessInfo.processInfo.systemUptime) : nil }
            speedTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                    guard let self, self.activeReport == reportID, self.transferring, !self.batchCancelled else { return }
                    self.updateSpeed()
                }
            }
            callback = { @Sendable [weak self] (chunk: String) in
                Task<Void, Never> { @MainActor [weak self] in
                    if let self, self.activeReport == reportID { self.receiveProgress(chunk) }
                }
            }
        }
        defer { speedTask?.cancel(); if activeReport == reportID { activeReport = nil } }
        let onOutput = callback
        let result = try await Task.detached(priority: .userInitiated) {
            try runner.run(executable, args, output: onOutput)
        }.value
        if report, let regex = try? NSRegularExpression(pattern: "([0-9]+(?:\\.[0-9]+)?) MB/s") {
            let text = result as NSString
            if let match = regex.matches(in: result, range: NSRange(location: 0, length: text.length)).last,
               let value = Double(text.substring(with: match.range(at: 1))) {
                speedMBps = value; speedIsAverage = true
            }
        }
        return result
    }

    func updateSpeed() {
        guard let fraction = progress else { return }
        if let value = speedMeter?.sample(fraction: fraction, at: ProcessInfo.processInfo.systemUptime) { speedMBps = value }
    }

    func remoteTransferBytes(_ entry: PhoneFile) async -> Double? {
        let script = entry.isDirectory
            ? "find \(shellQuote(entry.path)) -type f -exec stat -c %s {} +"
            : "stat -c %s \(shellQuote(entry.path))"
        guard let output = try? await execute(["-s", serial, "shell", script]) else { return nil }
        let rows = output.split(whereSeparator: \.isWhitespace)
        let values = rows.compactMap { Double($0) }
        guard !values.isEmpty, values.count == rows.count, values.allSatisfy({ $0 >= 0 && $0.isFinite }) else { return nil }
        return values.reduce(0, +)
    }

    func receiveProgress(_ text: String) {
        guard transferring, !batchCancelled else { return }
        guard let value = progressParser.consume(text) else { return }
        progress = max(progress ?? 0, Self.itemFraction(value))
        // All bytes are sent, but the copy is not safe until verification finishes.
        if value >= 1, !transferName.isEmpty { status = "Checking \(transferName)…" }
    }

    /// Byte progress for an item in flight. Completion (1.0) is reserved for the end of the batch,
    /// so a full bar never appears while files are still being verified.
    nonisolated static func itemFraction(_ value: Double) -> Double { min(0.99, max(0, value)) }

    func connect(allowAutomaticSelection: Bool = true) {
        guard !busy else { return }
        busy = true; transferComplete = false; progress = nil; speedMBps = nil; speedIsAverage = false; runner.resetCancellation()
        Task {
            defer { busy = false }
            do {
                let result = try await execute(["devices", "-l"])
                var found: [Phone] = []
                var unauthorized = false
                for line in result.split(separator: "\n") {
                    let fields = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                    guard fields.count >= 2, !line.hasPrefix("List"), !line.hasPrefix("*") else { continue }
                    if fields[1] == "unauthorized" { unauthorized = true }
                    if fields[1] == "device" {
                        let name = fields.first(where: { $0.hasPrefix("model:") })?.dropFirst(6).replacingOccurrences(of: "_", with: " ") ?? fields[0]
                        found.append(Phone(id: fields[0], name: name))
                    }
                }
                phones = found
                if !found.contains(where: { $0.id == serial }) { serial = allowAutomaticSelection ? found.first?.id ?? "" : "" }
                if found.isEmpty || serial.isEmpty {
                    files = []; selection = []
                    storages = [.internalStorage]; selectedStorage = "/sdcard"
                    status = !allowAutomaticSelection && !found.isEmpty ? "The selected phone is not connected. No other phone was selected." : unauthorized ? "Unlock your phone and accept ‘Allow USB debugging?’ for this Mac, then click Connect again." : "No authorized phone found. Enable USB debugging and connect a USB data cable."
                    log(status)
                } else {
                    if let pairing = wirelessPairing {
                        let info = try await Task.detached { let client = WirelessClient(pairing); defer { client.close() }; return try client.info() }.value
                        peerIsComputer = info.platform == "mac" || info.platform == "windows"
                        verifiedWireless = PeerRuntime.available && info.capabilities?.contains("resume-upload") == true
                        peerCanWrite = info.allowsWrite
                        peerCanDelete = info.allowsDelete
                        storages = info.storages.map { PhoneStorage(id: $0.path, name: $0.name) }
                    } else {
                    peerCanWrite = true; peerCanDelete = true
                    let volumes = (try? await execute(["-s", serial, "shell", "sm list-volumes public"])) ?? ""
                    storages = PhoneStorage.discover(from: volumes)
                    }
                    if !storages.contains(where: { $0.id == selectedStorage }) { selectedStorage = "/sdcard" }
                    remotePath = storageRoot
                    try await loadFiles()
                }
            } catch { fail(error) }
        }
    }

    func loadFiles() async throws {
        guard !serial.isEmpty else { return }
        let path = remotePath
        let device = serial
        listingRevision += 1
        let revision = listingRevision
        let base = shellQuote(path)
        let script = "[ -d \(base) ] && [ -r \(base) ] || { echo 'Storage unavailable. Reconnect your phone or reinsert the memory card.' >&2; exit 1; }; for f in \(base)/* \(base)/.[!.]* \(base)/..?*; do [ -e \"$f\" ] || continue; if [ -d \"$f\" ]; then printf 'D\\t%s\\n' \"$f\"; else printf 'F\\t%s\\n' \"$f\"; fi; done"
        let loaded: [PhoneFile]
        if let pairing = wirelessPairing {
            loaded = try await Task.detached {
                let client = WirelessClient(pairing); defer { client.close() }
                return try client.entries("list", path).map { PhoneFile(path: $0.path, isDirectory: $0.directory) }
            }.value
        } else {
            let output = try await execute(["-s", device, "shell", script], browsing: true)
            var seen = Set<String>()
            loaded = output.split(separator: "\n").compactMap { row in
                let values = row.split(separator: "\t", maxSplits: 1).map(String.init)
                guard values.count == 2, values[0] == "D" || values[0] == "F" else { return nil }
                let child = values[1]
                guard child.hasPrefix(path + "/"), (child as NSString).deletingLastPathComponent == path,
                      child.rangeOfCharacter(from: .controlCharacters) == nil, seen.insert(child).inserted else { return nil }
                return PhoneFile(path: child, isDirectory: values[0] == "D")
            }
        }
        // Discard a slow response if the user has already switched folders/storage.
        guard path == remotePath, device == serial, revision == listingRevision else { return }
        files = loaded.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        if transferring { selection.formIntersection(Set(files.map(\.path))) } else { selection = [] }
        browseError = nil
        if !transferring { status = "Connected · \(files.count) items in \(remoteDisplayPath)" }
    }

    func navigate(_ path: String) {
        guard canAddTransfer, !serial.isEmpty else { return }
        guard path == storageRoot || path.hasPrefix(storageRoot + "/") else { return }
        let id = UUID()
        let ownsBusy = !busy
        navigationID = id
        files = []; selection = []; browseError = nil
        remotePath = path; browsingPhone = true
        if ownsBusy { busy = true }
        Task {
            defer {
                if navigationID == id {
                    browsingPhone = false
                    if ownsBusy { busy = false; if !queuePaused { startNextJob() } }
                }
            }
            do { try await loadFiles() }
            catch {
                guard navigationID == id else { return }
                browseError = error.localizedDescription
                log("Could not browse \(path): \(error.localizedDescription)")
                if !transferring { status = error.localizedDescription }
            }
        }
    }

    func switchStorage() { navigate(storageRoot) }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.prompt = "Use this folder"
        if panel.runModal() == .OK, let url = panel.url { navigateLocal(url) }
    }

    func download() {
        let selected = files.filter { selection.contains($0.path) }
        download(entries: selected, into: destination)
    }

    func download(entries selected: [PhoneFile], into target: URL, localMount: MountBinding? = nil) {
        guard !selected.isEmpty else { return }
        submit(TransferJob(device: serial, operation: .download(selected, target), localMount: localMount))
    }

    private func submit(_ job: TransferJob) {
        guard canAddTransfer, !serial.isEmpty else { return }
        transferComplete = false
        do { try job.localMount?.validate() } catch { fail(error); return }
        queuedJobs.append(job)
        log("Added to queue: \(job.title) → \(job.target)")
        if !busy && !queuePaused { startNextJob() }
    }

    private func startNextJob() {
        guard !busy, !queuePaused, let job = queuedJobs.first else { return }
        guard job.device == serial, !serial.isEmpty else {
            queuePaused = true
            fail(BridgeError.message("Queue paused. Reconnect the phone used when these copies were added, then resume."))
            return
        }
        do { try job.localMount?.validate() } catch { fail(error); return }
        activeLocalMount = job.localMount
        queuedJobs.removeFirst()
        switch job.operation {
        case .download(let entries, let target): startDownload(entries: entries, into: target)
        case .upload(let urls, let target): startUpload(urls: urls, into: target)
        }
    }

    func removeQueuedJob(_ id: UUID) {
        queuedJobs.removeAll { $0.id == id }
        if queuedJobs.isEmpty { queuePaused = false }
    }

    func clearQueue() { queuedJobs = []; queuePaused = false }
    func resumeQueue() {
        guard !busy, !queuedJobs.isEmpty else { return }
        queuePaused = false; batchCancelled = false; errorMessage = nil
        startNextJob()
    }

    private func canRecover(upload: Bool, source: String, parent: String) async throws -> Bool {
        guard verifiedWireless, let pairing = wirelessPairing else { return false }
        return try await Task.detached { try PeerTransferProcess().run(pairing, upload: upload, source: source, parent: parent, preflight: true).trimmingCharacters(in: .whitespacesAndNewlines) == "ALLOWED" }.value
    }

    private func directUSBService() -> USBTransferService {
        let executable = adb
        let maintenanceRunner = CommandRunner()
        return USBTransferService(
            serial: serial,
            execute: { [weak self] arguments, report in
                guard let self else { throw BridgeError.message("The transfer session ended.") }
                return try await self.execute(arguments, report: report)
            },
            maintenanceExecute: { arguments in
                try await Task.detached(priority: .utility) {
                    try maintenanceRunner.run(executable, arguments)
                }.value
            },
            checkCancellation: { [weak self] in
                guard let self else { throw BridgeError.message("The transfer session ended.") }
                try self.checkCancelled()
            }
        )
    }

    private func startDownload(entries selected: [PhoneFile], into target: URL) {
        guard !busy, !serial.isEmpty, !selected.isEmpty else { return }
        beginTransfer()
        var completedItems = 0
        Task {
            let liveRefresh = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 750_000_000) } catch { return }
                    guard let self, self.transferring else { return }
                    self.refreshLocal(preservingSelection: true)
                }
            }
            defer {
                liveRefresh.cancel()
                refreshLocal(preservingSelection: true)
                endTransfer()
            }
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                let usb = wirelessPairing == nil && verifyUSBTransfers ? directUSBService() : nil
                // Check the entire batch before copying anything. Existing files are never silently overwritten.
                for entry in selected {
                    let recoverable = try await canRecover(upload: false, source: entry.path, parent: target.path)
                    if FileManager.default.fileExists(atPath: target.appendingPathComponent(entry.name).path) && !recoverable {
                        throw BridgeError.message("‘\(entry.name)’ already exists in the destination. Choose a different folder to avoid overwriting it.")
                    }
                }
                for (index, entry) in selected.enumerated() {
                    try checkCancelled()
                    prepareItem(entry.name, index: index, count: selected.count)
                    status = "Copying \(index + 1)/\(selected.count): \(entry.name)"
                    log(status)
                    itemBytes = await remoteTransferBytes(entry)
                    try checkCancelled()
                    let result: String
                    if let usb {
                        result = try await usb.download(remotePath: entry.path, into: target)
                    } else {
                        result = try await execute(["-s", serial, "pull", "-a", entry.path, target.path], report: true)
                    }
                    log(result.trimmingCharacters(in: .whitespacesAndNewlines))
                    refreshLocal(preservingSelection: true)
                    completedItems += 1
                }
                try checkCancelled()
                status = "Finished copying \(selected.count) items to your Mac."
                log(status)
                progress = 1
                transferComplete = true
                refreshLocal()
            } catch {
                if verifiedWireless, completedItems < selected.count { queuedJobs.insert(TransferJob(device: serial, operation: .download(Array(selected.dropFirst(completedItems)), target), localMount: activeLocalMount), at: 0) }
                fail(error)
            }
        }
    }

    func upload() {
        guard canAddTransfer, !serial.isEmpty else { return }
        upload(urls: localFiles.filter { localSelection.contains($0.path) }.map { URL(fileURLWithPath: $0.path) }, into: remotePath)
    }

    func upload(urls selected: [URL], into remote: String, localMount: MountBinding? = nil) {
        guard !selected.isEmpty else { return }
        guard wirelessPairing == nil || peerCanWrite else {
            fail(BridgeError.message("This shared device does not allow uploads or new folders.")); return
        }
        submit(TransferJob(device: serial, operation: .upload(selected, remote), localMount: localMount))
    }

    private func startUpload(urls selected: [URL], into remote: String) {
        guard !busy, !serial.isEmpty, !selected.isEmpty else { return }
        guard selected.allSatisfy({ $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }) else {
            fail(BridgeError.message("A selected Mac file is no longer available.")); return
        }
        guard Set(selected.map(\.lastPathComponent)).count == selected.count else {
            fail(BridgeError.message("The selected files have duplicate names. Copy them in separate batches.")); return
        }
        beginTransfer()
        var completedItems = 0
        Task {
            defer { endTransfer() }
            do {
                let usb = wirelessPairing == nil && verifyUSBTransfers ? directUSBService() : nil
                for url in selected {
                    let fullPath = remote + "/" + url.lastPathComponent
                    let exists = try await execute(["-s", serial, "shell", "if [ -e \(shellQuote(fullPath)) ]; then echo EXISTS; else echo ABSENT; fi"])
                    let recoverable = try await canRecover(upload: true, source: url.path, parent: remote + "/")
                    if exists.trimmingCharacters(in: .whitespacesAndNewlines) == "EXISTS" && !recoverable {
                        throw BridgeError.message("‘\(url.lastPathComponent)’ already exists on your phone. Open another destination folder to avoid overwriting it.")
                    }
                }
                for (index, url) in selected.enumerated() {
                    try checkCancelled()
                    prepareItem(url.lastPathComponent, index: index, count: selected.count)
                    status = "Sending \(index + 1)/\(selected.count): \(url.lastPathComponent)"
                    log(status)
                    itemBytes = try? await Task.detached(priority: .userInitiated) { try localTransferBytes(url) }.value
                    try checkCancelled()
                    let result: String
                    if let usb {
                        result = try await usb.upload(localURL: url, into: remote)
                    } else {
                        result = try await execute(["-s", serial, "push", url.path, remote + "/"], report: true)
                    }
                    log(result.trimmingCharacters(in: .whitespacesAndNewlines))
                    try checkCancelled()
                    let copyStatus = status
                    do { try await loadFiles() }
                    catch { browseError = error.localizedDescription; log("Could not refresh phone view: " + error.localizedDescription) }
                    status = copyStatus
                    completedItems += 1
                }
                try checkCancelled()
                status = "Finished copying \(selected.count) items to your phone."
                log(status); progress = 1; transferComplete = true
            } catch {
                if verifiedWireless, completedItems < selected.count { queuedJobs.insert(TransferJob(device: serial, operation: .upload(Array(selected.dropFirst(completedItems)), remote), localMount: activeLocalMount), at: 0) }
                fail(error)
            }
        }
    }

    func createFolder(named input: String, phone: Bool, parent: String, device: String = "") {
        guard !busy else { return }
        guard !phone || wirelessPairing == nil || peerCanWrite else {
            fail(BridgeError.message("This shared device does not allow uploads or new folders.")); return
        }
        guard parent == (phone ? remotePath : destination.path), !phone || (!device.isEmpty && device == serial),
              !phone || (parent == storageRoot || parent.hasPrefix(storageRoot + "/")) else {
            fail(BridgeError.message("The destination changed. Open New folder again.")); return
        }
        let name: String
        do { name = try validatedFolderName(input) } catch { fail(error); return }
        let path = (parent as NSString).appendingPathComponent(name)
        busy = true
        Task {
            defer { busy = false; if !queuePaused { startNextJob() } }
            do {
                if phone {
                    _ = try await execute(["-s", device, "shell", "mkdir -- \(shellQuote(path))"], browsing: true)
                    try await loadFiles()
                } else {
                    guard Darwin.mkdir(path, 0o777) == 0 else {
                        if errno == EEXIST { throw BridgeError.message("A file or folder with this name already exists.") }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    refreshLocal(preservingSelection: true)
                }
                status = "Created folder: \(name)"
                log("Created folder on \(phone ? "phone" : "Mac"): \(path)")
            } catch {
                status = "Could not create folder: \(error.localizedDescription)"
                errorMessage = status; log(status)
            }
        }
    }

    func delete(entries: [PhoneFile], phone: Bool, device: String) {
        guard !busy, !entries.isEmpty else { return }
        guard !phone || wirelessPairing == nil || peerCanDelete else {
            fail(BridgeError.message("Permanent deletion is disabled by the sharing device.")); return
        }
        let listed = phone ? files : localFiles
        let folder = phone ? remotePath : destination.path
        // Only the displayed children can be removed; never a storage root or parent.
        guard entries.allSatisfy({ entry in
            listed.contains(entry) && entry.path != folder &&
            (entry.path as NSString).deletingLastPathComponent == folder &&
            ![".", ".."].contains(entry.name) &&
            (!phone || !storages.contains(where: { $0.id == entry.path }))
        }), !phone || (!device.isEmpty && device == serial) else {
            fail(BridgeError.message("The selection changed. Select the files again before deleting.")); return
        }
        busy = true; transferComplete = false; runner.resetCancellation()
        status = phone ? "Deleting selected phone files…" : "Moving selected files to Trash…"
        Task {
            defer { busy = false }
            var removed = 0
            do {
                for entry in entries {
                    if phone {
                        _ = try await execute(["-s", device, "shell", "rm -r -- \(shellQuote(entry.path))"])
                    } else {
                        let url = URL(fileURLWithPath: entry.path)
                        try await Task.detached(priority: .userInitiated) {
                            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                        }.value
                    }
                    removed += 1
                    log("\(phone ? "Deleted" : "Moved to Trash"): \(entry.name)")
                }
                if phone { try await loadFiles() } else { refreshLocal() }
                status = phone ? "Deleted \(removed) item(s) from your phone." : "Moved \(removed) item(s) to Trash."
            } catch {
                if phone { try? await loadFiles() } else { refreshLocal() }
                fail(BridgeError.message("\(removed) item(s) removed. \(error.localizedDescription) Check the refreshed list before retrying."))
            }
        }
    }

    func prepareItem(_ name: String, index: Int, count: Int) {
        transferName = name; transferItem = index + 1; transferCount = count
        progress = nil; progressParser = TransferProgressParser()
        itemBytes = nil; speedMeter = nil; speedMBps = nil; speedIsAverage = false
    }
    func beginTransfer() { speedMBps = nil; speedIsAverage = false; itemBytes = nil; speedMeter = nil; busy = true; transferring = true; progress = nil; transferComplete = false; transferName = "Preparing files…"; transferItem = 0; transferCount = 0; batchCancelled = false; runner.resetCancellation() }
    func endTransfer() {
        activeLocalMount = nil
        transferring = false; busy = false
        if queuedJobs.isEmpty { queuePaused = false }
        if !queuePaused { startNextJob() }
    }
    func checkCancelled() throws {
        if batchCancelled { throw BridgeError.message("Transfer cancelled. Partial files may remain; check them before retrying.") }
        try activeLocalMount?.validate()
    }
    func cancel() { queuePaused = true; batchCancelled = true; runner.cancel(); status = "Cancelling…" }
    func fail(_ error: Error) { if transferring || !queuedJobs.isEmpty { queuePaused = true }; status = error.localizedDescription; errorMessage = status; log(status); progress = nil }
}

private struct SkiffRootView: View {
    var body: some View {
        UnifiedWorkspaceView()
    }
}

@main struct SkiffApp: App {
    @NSApplicationDelegateAdaptor(SkiffApplicationDelegate.self) private var applicationDelegate
    var body: some Scene {
        WindowGroup { SkiffRootView().preferredColorScheme(.dark).tint(SkiffPalette.blue) }
        .windowStyle(.titleBar)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}
