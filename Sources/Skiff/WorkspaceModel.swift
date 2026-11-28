import AppKit
import Combine
import Darwin
import UniformTypeIdentifiers

@MainActor
final class WorkspaceModel: ObservableObject {
    let local: LocalCopyModel
    let phone: BridgeModel
    let sharing: ComputerSharingModel
    let formatter: VolumeFormatModel
    @Published var left: WorkspaceEndpoint
    @Published var right: WorkspaceEndpoint
    @Published var volumes: [WorkspaceVolume] = []
    @Published var usbPhones: [Phone] = []
    @Published var discoveryMessage = "Device discovery is read-only. Choose storage on each side."
    @Published var errorMessage: String?
    @Published var administrativeBusy = false
    @Published var administrativeStatus = ""
    @Published var lastOperation = "local"
    private var subscriptions = Set<AnyCancellable>()
    private var refreshing = false
    private var remoteAnchor: String?
    private let preferences: UserDefaults
    private let readUSB: @Sendable () async throws -> String

    init(local: LocalCopyModel? = nil, phone: BridgeModel? = nil, sharing: ComputerSharingModel? = nil,
         formatter: VolumeFormatModel? = nil, preferences: UserDefaults = .standard,
         readUSB: @escaping @Sendable () async throws -> String = {
             let executable = BridgeModel.usbExecutable
             return try await Task.detached(priority: .utility) { try CommandRunner().run(executable, ["devices", "-l"]) }.value
         }) {
        self.preferences = preferences
        self.readUSB = readUSB
        self.local = local ?? LocalCopyModel(preferences: preferences)
        self.phone = phone ?? BridgeModel()
        self.sharing = sharing ?? ComputerSharingModel()
        self.formatter = formatter ?? .shared
        let mounted = WorkspaceVolume.discover()
        volumes = mounted
        left = Self.localEndpoint(for: self.local.leftFolder, volumes: mounted)
        right = Self.localEndpoint(for: self.local.rightFolder, volumes: mounted)
        for publisher in [self.local.objectWillChange, self.phone.objectWillChange, self.sharing.objectWillChange, self.formatter.objectWillChange, WorkspaceActivity.shared.objectWillChange] {
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
        self.phone.$busy.dropFirst().sink { [weak self] busy in
            if !busy { Task { @MainActor [weak self] in self?.refreshLocalPanes() } }
        }.store(in: &subscriptions)
        self.phone.$selection.removeDuplicates().dropFirst().sink { [weak self] _ in self?.remoteAnchor = nil }.store(in: &subscriptions)
        WorkspaceActivity.shared.register(self)
    }

    var busy: Bool { local.busy || phone.busy || administrativeBusy || WorkspaceActivity.shared.formatting }
    var canChangeStorage: Bool { !busy && phone.queuedJobs.isEmpty }
    var canBrowse: Bool { !local.busy && !administrativeBusy && !WorkspaceActivity.shared.formatting && (!phone.busy || phone.canAddTransfer) }
    var status: String {
        if WorkspaceActivity.shared.formatting || lastOperation == "format" { return formatter.message }
        if lastOperation == "phone" { return phone.status }
        if lastOperation == "maintenance" { return administrativeStatus }
        return local.status
    }
    var progress: Double? { lastOperation == "phone" ? phone.progress : lastOperation == "local" ? local.progress : nil }
    var speed: Double? { lastOperation == "phone" ? phone.speedMBps : lastOperation == "local" ? local.speedMBps : nil }
    var complete: Bool { lastOperation == "phone" ? phone.transferComplete : lastOperation == "local" && local.transferComplete }
    func endpoint(_ left: Bool) -> WorkspaceEndpoint { left ? self.left : right }
    func folder(_ left: Bool) -> URL { left ? local.leftFolder : local.rightFolder }
    func setEndpoint(_ endpoint: WorkspaceEndpoint, left: Bool) { if left { self.left = endpoint } else { right = endpoint } }

    static func localEndpoint(for folder: URL, volumes: [WorkspaceVolume]) -> WorkspaceEndpoint {
        let path = folder.resolvingSymlinksInPath().path
        if let volume = volumes.first(where: { path == $0.root.path || path.hasPrefix($0.root.path + "/") }) { return .drive(volume) }
        if path.hasPrefix("/Volumes/") { return .unavailable(folder.path) }
        return .mac
    }

    func available(_ endpoint: WorkspaceEndpoint, left: Bool) -> Bool {
        switch endpoint {
        case .mac:
            var fresh = URL(fileURLWithPath: folder(left).path, isDirectory: true)
            fresh.removeAllCachedResourceValues()
            return (try? fresh.resourceValues(forKeys: [.isDirectoryKey, .volumeIsInternalKey])).map { $0.isDirectory == true && $0.volumeIsInternal == true } == true
        case .drive(let volume): return (try? volume.binding.validate()) != nil
        case .phone(let snapshot):
            return phone.serial == snapshot.id && (snapshot.network ? phone.connectionMode == "Network" : phone.connectionMode == "USB" && usbPhones.contains { $0.id == snapshot.id })
        case .unavailable: return false
        }
    }

    func refreshDevices() async {
        guard !refreshing, !WorkspaceActivity.shared.formatting else { return }
        refreshing = true
        defer { refreshing = false }
        let foundVolumes = WorkspaceVolume.discover()
        let changed = foundVolumes != volumes
        volumes = foundVolumes; local.mountedVolumes = foundVolumes.map(\.root)
        do {
            let output = try await readUSB()
            let found = USBDeviceDiscovery.parse(output)
            usbPhones = found.phones
            discoveryMessage = found.unauthorized ? "Unlock the phone and approve USB debugging to make it available." : "Connected devices appear in the storage menus. Copy destinations never switch automatically."
        } catch { usbPhones = []; discoveryMessage = "USB discovery unavailable: \(error.localizedDescription)" }
        if changed && !local.busy && !phone.busy { refreshLocalPanes() }
        if !busy { await formatter.refresh() }
    }

    func refreshLocalPanes() {
        for side in [true, false] where !endpoint(side).isPhone {
            if available(endpoint(side), left: side) { local.refresh(left: side) }
            else if side { local.leftFiles = []; local.leftSelection = []; local.leftError = "Selected storage disconnected or changed. Choose it again." }
            else { local.rightFiles = []; local.rightSelection = []; local.rightError = "Selected storage disconnected or changed. Choose it again." }
        }
    }

    func invalidateFormattedPanes(_ target: FormatVolume) {
        var changed = false
        for side in [true, false] {
            if case .drive(let volume) = endpoint(side), volume.root.path == target.mountPoint || volume.uuid.caseInsensitiveCompare(target.volumeUUID) == .orderedSame {
                setEndpoint(.unavailable(folder(side).path), left: side)
                if side { local.leftFiles = []; local.leftSelection = []; local.leftError = "Format attempt finished. Select the volume again." }
                else { local.rightFiles = []; local.rightSelection = []; local.rightError = "Format attempt finished. Select the volume again." }
                changed = true
            }
        }
        if changed { phone.selection = []; lastOperation = "format" }
    }

    func chooseMac(left: Bool) {
        guard canChangeStorage else { return }
        let saved = preferences.string(forKey: left ? "workspaceLeftMacFolder" : "workspaceRightMacFolder")
        navigateLocal(saved.map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"), left: left)
    }

    func chooseDrive(_ volume: WorkspaceVolume, left: Bool) {
        guard canChangeStorage else { return }
        do { try volume.binding.validate(); navigateLocal(volume.root, left: left) }
        catch { errorMessage = error.localizedDescription }
    }

    func navigateLocal(_ folder: URL, left: Bool) {
        guard canBrowse else { return }
        let next = Self.localEndpoint(for: folder, volumes: volumes)
        guard canChangeStorage || next == endpoint(left) else {
            errorMessage = "Finish or clear the queue before switching storage devices."
            return
        }
        guard !next.isPhone else { return }
        setEndpoint(next, left: left)
        local.navigate(folder, left: left)
        if next == .mac { preferences.set(folder.path, forKey: left ? "workspaceLeftMacFolder" : "workspaceRightMacFolder") }
    }

    func chooseFolder(left: Bool) {
        guard canBrowse else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.directoryURL = folder(left); panel.prompt = "Use this folder"
        if panel.runModal() == .OK, let url = panel.url { navigateLocal(url, left: left) }
    }

    func choosePhone(_ selected: Phone, left: Bool) async {
        guard canChangeStorage, !endpoint(!left).isPhone else { return }
        lastOperation = "phone"
        phone.errorMessage = nil
        phone.selectUSBDevice(selected.id)
        while phone.busy { do { try await Task.sleep(nanoseconds: 20_000_000) } catch { phone.cancel(); return } }
        guard phone.serial == selected.id, phone.errorMessage == nil else { errorMessage = phone.status; return }
        usbPhones = phone.phones
        phone.selection = []; remoteAnchor = nil
        setEndpoint(.phone(WorkspacePhone(id: selected.id, name: selected.name, network: false)), left: left)
    }

    func pairNetwork(_ link: String, left preferred: Bool? = nil) async {
        guard canChangeStorage else { errorMessage = "Finish or clear the queue before pairing another device."; return }
        do { _ = try WirelessPairing(link: link) } catch { errorMessage = error.localizedDescription; return }
        let side = preferred ?? left.isPhone
        guard !endpoint(!side).isPhone else { errorMessage = "The remote device is already on the other side. Use Swap sides first."; return }
        lastOperation = "phone"
        phone.errorMessage = nil
        phone.pairWireless(link)
        while phone.busy { do { try await Task.sleep(nanoseconds: 20_000_000) } catch { phone.cancel(); return } }
        guard phone.connectionMode == "Network", !phone.serial.isEmpty, phone.errorMessage == nil else { errorMessage = phone.status; return }
        let name = phone.phones.first?.name ?? "Paired device"
        phone.selection = []; remoteAnchor = nil
        setEndpoint(.phone(WorkspacePhone(id: phone.serial, name: name, network: true)), left: side)
    }

    func useUSB() async {
        guard canChangeStorage else { return }
        let previousLeft = left, previousRight = right, previousLeftFolder = local.leftFolder, previousRightFolder = local.rightFolder
        let previousRemotePath = phone.remotePath
        await refreshDevices()
        guard canChangeStorage, left == previousLeft, right == previousRight,
              local.leftFolder == previousLeftFolder, local.rightFolder == previousRightFolder, phone.remotePath == previousRemotePath else { return }
        guard usbPhones.count == 1, let selected = usbPhones.first else {
            errorMessage = usbPhones.isEmpty ? "Connect and authorize a USB phone, then select it in a storage menu." : "Multiple phones are connected. Select the intended phone in a storage menu; none was guessed."
            return
        }
        await choosePhone(selected, left: left.isPhone)
    }

    func swapSides() {
        guard canChangeStorage else { return }
        let oldLeft = left, oldRight = right, oldFolder = local.leftFolder
        local.navigate(local.rightFolder, left: true); local.navigate(oldFolder, left: false)
        left = oldRight; right = oldLeft; phone.selection = []; remoteAnchor = nil
        lastOperation = "maintenance"; administrativeStatus = "Sides swapped. Select items before copying."
    }

    func canCopy(fromLeft: Bool) -> Bool {
        guard canBrowse, available(endpoint(fromLeft), left: fromLeft), available(endpoint(!fromLeft), left: !fromLeft),
              !(left.isPhone && right.isPhone) else { return false }
        if endpoint(fromLeft).isPhone { return !phone.selection.isEmpty && !phone.browsingPhone }
        return !(fromLeft ? local.leftSelection : local.rightSelection).isEmpty && (!endpoint(!fromLeft).isPhone || phone.peerCanWrite)
    }

    func copy(fromLeft: Bool) {
        guard canCopy(fromLeft: fromLeft) else { return }
        copyPaths(selectedFiles(left: fromLeft).map(\.path), fromLeft: fromLeft)
    }

    func copyPaths(_ paths: [String], fromLeft: Bool, into child: PhoneFile? = nil) {
        guard canBrowse, available(endpoint(fromLeft), left: fromLeft), available(endpoint(!fromLeft), left: !fromLeft),
              !(left.isPhone && right.isPhone), !paths.isEmpty, Set(paths).count == paths.count else { return }
        let listed = endpoint(fromLeft).isPhone ? phone.files : fromLeft ? local.leftFiles : local.rightFiles
        let selected = listed.filter { paths.contains($0.path) }
        guard selected.count == paths.count else { errorMessage = "The dragged selection changed. Select the files again."; return }
        do { try validateDropFolder(child, left: !fromLeft) } catch { errorMessage = error.localizedDescription; return }
        let source = endpoint(fromLeft), destination = endpoint(!fromLeft)
        if source.isPhone {
            guard !phone.browsingPhone else { return }
            lastOperation = "phone"
            phone.download(entries: selected, into: child.map { URL(fileURLWithPath: $0.path) } ?? folder(!fromLeft), localMount: destination.mount)
        } else if destination.isPhone {
            guard phone.peerCanWrite else { errorMessage = "Uploads are disabled by the sharing device."; return }
            lastOperation = "phone"
            phone.upload(urls: selected.map { URL(fileURLWithPath: $0.path) }, into: child?.path ?? phone.remotePath, localMount: source.mount)
        } else {
            lastOperation = "local"
            let mounts = [source.mount, destination.mount].compactMap { $0 }
            local.copyItems(selected.map { URL(fileURLWithPath: $0.path) }, into: child.map { URL(fileURLWithPath: $0.path) } ?? folder(!fromLeft)) {
                for mount in mounts { try mount.validate() }
            }
        }
    }

    private func validateDropFolder(_ folder: PhoneFile?, left: Bool) throws {
        guard let folder else { return }
        let files = endpoint(left).isPhone ? phone.files : left ? local.leftFiles : local.rightFiles
        guard folder.isDirectory, files.contains(folder) else { throw BridgeError.message("The destination folder changed. Drop again.") }
        if !endpoint(left).isPhone,
           try URL(fileURLWithPath: folder.path).resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw BridgeError.message("Drop into a real folder, not a symbolic link.")
        }
    }

    private func identity(_ endpoint: WorkspaceEndpoint) -> String {
        switch endpoint {
        case .mac: return "mac"
        case .drive(let volume): return "volume:" + volume.uuid
        case .phone(let phone): return (phone.network ? "network:" : "usb:") + phone.id
        case .unavailable: return "unavailable"
        }
    }
    private func displayedPath(_ left: Bool) -> String { endpoint(left).isPhone ? phone.remotePath : folder(left).path }

    func dragProvider(_ file: PhoneFile, left: Bool) -> NSItemProvider {
        let provider = NSItemProvider()
        guard canBrowse, available(endpoint(left), left: left) else { return provider }
        let selected = selectedFiles(left: left)
        let files = selected.contains(file) ? selected : [file]
        let payload = WorkspaceDragPayload(left: left, identity: identity(endpoint(left)), parent: displayedPath(left), paths: files.map(\.path))
        guard let data = try? JSONEncoder().encode(payload) else { return provider }
        provider.suggestedName = file.name
        provider.registerDataRepresentation(forTypeIdentifier: workspaceDragType.identifier, visibility: .ownProcess) { completion in completion(data, nil); return nil }
        return provider
    }

    func acceptDrop(_ providers: [NSItemProvider], left: Bool, into child: PhoneFile? = nil) -> Bool {
        guard canBrowse, available(endpoint(left), left: left) else { return false }
        let destination = endpoint(left), parent = displayedPath(left)
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(workspaceDragType.identifier) }) {
            provider.loadDataRepresentation(forTypeIdentifier: workspaceDragType.identifier) { [weak self] data, _ in
                guard let self, let data, let payload = try? JSONDecoder().decode(WorkspaceDragPayload.self, from: data) else { return }
                Task { @MainActor in
                    guard payload.left != left, self.endpoint(left) == destination, self.displayedPath(left) == parent,
                          self.identity(self.endpoint(payload.left)) == payload.identity, self.displayedPath(payload.left) == payload.parent else { return }
                    self.copyPaths(payload.paths, fromLeft: payload.left, into: child)
                }
            }
            return true
        }
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty else { return false }
        let sourceVolumes = volumes
        Task {
            var urls: [URL] = []
            for provider in files {
                let url: URL? = await withCheckedContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                        continuation.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                    }
                }
                if let url, url.isFileURL { urls.append(url) }
            }
            guard urls.count == files.count, endpoint(left) == destination, displayedPath(left) == parent else { return }
            copyImportedFiles(urls, toLeft: left, into: child, sourceVolumes: sourceVolumes)
        }
        return true
    }

    func copyImportedFiles(_ sources: [URL], toLeft: Bool, into child: PhoneFile? = nil, sourceVolumes: [WorkspaceVolume]? = nil) {
        guard canBrowse, available(endpoint(toLeft), left: toLeft), !sources.isEmpty else { return }
        do {
            try validateDropFolder(child, left: toLeft)
            var mounts = [endpoint(toLeft).mount].compactMap { $0 }
            for source in sources {
                let sourceEndpoint = Self.localEndpoint(for: source.deletingLastPathComponent(), volumes: sourceVolumes ?? volumes)
                if case .unavailable = sourceEndpoint { throw BridgeError.message("The source drive could not be identified safely. Select it again.") }
                if let mount = sourceEndpoint.mount { try mount.validate(); mounts.append(mount) }
            }
            if endpoint(toLeft).isPhone {
                guard phone.peerCanWrite else { throw BridgeError.message("Uploads are disabled by the sharing device.") }
                let sourceMounts = mounts.filter { $0 != endpoint(toLeft).mount }
                guard Set(sourceMounts).count <= 1 else { throw BridgeError.message("Queue source files from one external drive at a time.") }
                lastOperation = "phone"
                phone.upload(urls: sources, into: child?.path ?? phone.remotePath, localMount: sourceMounts.first)
            } else {
                lastOperation = "local"
                let captured = mounts
                local.copyItems(sources, into: child.map { URL(fileURLWithPath: $0.path) } ?? folder(toLeft)) {
                    for mount in captured { try mount.validate() }
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func selectRemote(_ file: PhoneFile, extending: Bool = false, toggling: Bool = false) {
        guard canBrowse, phone.files.contains(file) else { return }
        var selected = phone.selection
        let anchor = remoteAnchor ?? phone.files.first(where: { selected.contains($0.path) })?.path
        let nextAnchor: String
        if extending, let anchor, let start = phone.files.firstIndex(where: { $0.path == anchor }), let end = phone.files.firstIndex(of: file) {
            let range = Set(phone.files[min(start, end)...max(start, end)].map(\.path))
            selected = toggling ? selected.union(range) : range
            nextAnchor = anchor
        } else {
            if toggling { if selected.contains(file.path) { selected.remove(file.path) } else { selected.insert(file.path) } }
            else { selected = [file.path] }
            nextAnchor = file.path
        }
        phone.selection = selected
        remoteAnchor = nextAnchor
    }

    func cancel() { if local.busy { local.cancel() } else if phone.busy { phone.cancel() } }

    func createFolder(_ name: String, left: Bool) {
        guard canChangeStorage, available(endpoint(left), left: left) else { return }
        if endpoint(left).isPhone {
            lastOperation = "phone"
            phone.transferComplete = false; phone.progress = nil; phone.speedMBps = nil
            phone.createFolder(named: name, phone: true, parent: phone.remotePath, device: phone.serial)
        } else {
            do {
                let name = try validatedFolderName(name)
                try endpoint(left).mount?.validate()
                let path = folder(left).appendingPathComponent(name).path
                guard Darwin.mkdir(path, 0o777) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                local.refresh(left: left)
                lastOperation = "maintenance"; administrativeStatus = "Created folder: \(name)"
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func selectedFiles(left: Bool) -> [PhoneFile] {
        if endpoint(left).isPhone { return phone.files.filter { phone.selection.contains($0.path) } }
        let selected = left ? local.leftSelection : local.rightSelection
        return (left ? local.leftFiles : local.rightFiles).filter { selected.contains($0.path) }
    }

    func remove(_ entries: [PhoneFile], left: Bool, expected: WorkspaceEndpoint, parent: String) {
        guard canChangeStorage, endpoint(left) == expected, available(expected, left: left) else { return }
        if expected.isPhone {
            guard parent == phone.remotePath else { errorMessage = "The phone folder changed. Select the items again."; return }
            lastOperation = "phone"; phone.progress = nil; phone.speedMBps = nil
            phone.delete(entries: entries, phone: true, device: phone.serial)
            return
        }
        let folder = self.folder(left)
        let listed = left ? local.leftFiles : local.rightFiles
        guard parent == folder.path, !entries.isEmpty, entries.allSatisfy({ item in
            listed.contains(item) && URL(fileURLWithPath: item.path).deletingLastPathComponent().resolvingSymlinksInPath() == folder.resolvingSymlinksInPath()
        }) else { errorMessage = "The folder or selection changed. Select the items again."; return }
        administrativeBusy = true; lastOperation = "maintenance"; administrativeStatus = "Moving selected items to Trash..."
        Task {
            defer { administrativeBusy = false; refreshLocalPanes() }
            do {
                let binding = expected.mount
                try await Task.detached {
                    for item in entries { try binding?.validate(); try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil) }
                }.value
                administrativeStatus = "Moved \(entries.count) selected item(s) to Trash."
            } catch { errorMessage = error.localizedDescription; administrativeStatus = "Removal stopped: \(error.localizedDescription)" }
        }
    }
}
