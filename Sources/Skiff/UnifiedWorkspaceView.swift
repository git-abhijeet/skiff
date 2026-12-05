import SwiftUI
import AppKit

@MainActor
struct UnifiedWorkspaceView: View {
    @StateObject private var model: WorkspaceModel
    @State private var wireless = false
    @State private var computers = false
    @State private var setup = false
    @State private var pairingSide: Bool?
    @State private var newFolder: FolderAction?
    @State private var removal: RemovalAction?
    @State private var formatVolume: FormatVolume?

    init(model: WorkspaceModel? = nil) { _model = StateObject(wrappedValue: model ?? WorkspaceModel()) }

    private struct FolderAction: Identifiable {
        let id = UUID(); let left: Bool; let endpoint: WorkspaceEndpoint; let parent: String
    }
    private struct RemovalAction: Identifiable {
        let id = UUID(); let left: Bool; let endpoint: WorkspaceEndpoint; let parent: String; let files: [PhoneFile]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skiff").font(.system(size: 25, weight: .bold))
                    Text("Your files. One workspace.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Swap sides", systemImage: "arrow.left.arrow.right") { model.swapSides() }.disabled(!model.canChangeStorage)
                Menu("Connections") {
                    Button("Refresh connected devices") { Task { await model.refreshDevices() } }
                    Button("Wireless / laptop QR") { pairingSide = nil; wireless = true }
                    Button("Computers / pairing link") { pairingSide = nil; computers = true }
                    Button("USB setup") { setup = true }
                }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 13).padding(.vertical, 10)
                    .background(SkiffPalette.surface, in: RoundedRectangle(cornerRadius: 10)).disabled(!model.canChangeStorage)
                Menu("Drive tools") {
                    if model.formatter.volumes.isEmpty { Text("No eligible USB volumes connected") }
                    ForEach(model.formatter.volumes) { volume in
                        Button("Format \(volume.name) (\(volume.deviceIdentifier))...") { formatVolume = volume }
                    }
                    Divider()
                    Button("Refresh eligible volumes") { Task { await model.formatter.refresh() } }
                    Button("Open Disk Utility") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Disk Utility.app")) }
                }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 13).padding(.vertical, 10)
                    .background(SkiffPalette.surface, in: RoundedRectangle(cornerRadius: 10)).disabled(!model.canChangeStorage || WorkspaceActivity.shared.hasTransfersOrSharing)
            }.controlSize(.large).padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 16)
            HStack(spacing: 12) {
                Text(model.discoveryMessage).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                SkiffPill(title: "Originals kept", symbol: "shield.lefthalf.filled")
            }.padding(.horizontal, 24).padding(.bottom, 18)
            HStack(spacing: 16) {
                pane(left: true)
                pane(left: false)
            }.padding(.horizontal, 24).padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 8) {
                Text("TRANSFER CENTER").font(.system(size: 10, weight: .bold)).tracking(1.3).foregroundStyle(SkiffPalette.cyan)
                HStack {
                    if model.complete && !model.busy { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                    Text(model.status).font(.callout).textSelection(.enabled).lineLimit(3)
                    Spacer()
                    if model.busy && !WorkspaceActivity.shared.formatting && !model.administrativeBusy && (!model.phone.browsingPhone || model.phone.transferring || model.local.busy) {
                        Button("Cancel", role: .destructive) { model.cancel() }
                    }
                }
                if model.busy {
                    if let progress = model.progress { ProgressView(value: progress) }
                    else { ProgressView().progressViewStyle(.linear) }
                }
                if let speed = model.speed { Text(String(format: "Copy rate: %.1f MB/s", speed)).font(.caption).foregroundStyle(.secondary) }
                if !model.phone.queuedJobs.isEmpty { queue }
                if !model.sharing.links.isEmpty {
                    HStack { Text("This Mac is sharing \(model.sharing.folder?.lastPathComponent ?? "a folder").").font(.caption); Button("Stop sharing") { model.sharing.stop() } }
                }
                Text("Copy keeps originals and protects existing names. Formatting is a separate, confirmed erase operation.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Transfer details") {
                    ScrollView { Text(model.phone.activity.isEmpty ? "No phone transfers yet." : model.phone.activity).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 70)
                }.font(.caption)
            }.padding(18).modifier(SkiffPanel()).padding(.horizontal, 24).padding(.bottom, 20)
        }
        .frame(minWidth: 1020, minHeight: 760)
        .background(SkiffPalette.background).preferredColorScheme(.dark).tint(SkiffPalette.blue)
        .task {
            while !Task.isCancelled {
                await model.refreshDevices()
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { break }
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in Task { await model.refreshDevices() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in Task { await model.refreshDevices() } }
        .onOpenURL { url in Task { await model.pairNetwork(url.absoluteString) } }
        .sheet(isPresented: $wireless) {
            LaptopPairingView(pair: { link in Task { await model.pairNetwork(link, left: pairingSide) } }, useUSB: { Task { await model.useUSB() } })
        }
        .sheet(isPresented: $computers) { ComputerConnectionView(sharing: model.sharing, pair: { link in Task { await model.pairNetwork(link, left: pairingSide) } }) }
        .modifier(CodeApprovalAlert(sharing: model.sharing, enabled: !computers))
        .sheet(isPresented: $setup) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Connect Android over USB").font(.title2.bold())
                Text("Enable USB debugging, connect a USB data cable, unlock the phone and approve this Mac. Then select the detected phone in either storage menu.")
                Text("The other side can be a Mac folder or external drive. No file transfer starts automatically.")
                Button("Done") { setup = false }.keyboardShortcut(.defaultAction)
            }.padding(24).frame(width: 480)
        }
        .sheet(item: $newFolder) { action in
            WorkspaceFolderDialog(parent: action.parent) { name in
                guard model.endpoint(action.left) == action.endpoint, currentPath(action.left) == action.parent else { model.errorMessage = "Storage changed. Choose the folder again."; return }
                model.createFolder(name, left: action.left)
            }
        }
        .sheet(item: $formatVolume) { volume in VolumeFormatDialog(workspace: model, volume: volume) }
        .alert("Action needs attention", isPresented: errorPresented) { Button("OK") { clearErrors() } }
            message: { Text(model.errorMessage ?? model.local.errorMessage ?? model.phone.errorMessage ?? model.formatter.errorMessage ?? "") }
        .alert(removal?.endpoint.isPhone == true ? "Permanently delete selected files?" : "Move selected files to Trash?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { action in
            Button("Cancel", role: .cancel) { removal = nil }
            Button(action.endpoint.isPhone ? "Delete permanently" : "Move to Trash", role: .destructive) {
                model.remove(action.files, left: action.left, expected: action.endpoint, parent: action.parent); removal = nil
            }
        } message: { action in
            Text("\(action.files.count) selected item(s): \(action.files.prefix(3).map(\.name).joined(separator: ", ")). " + (action.endpoint.isPhone ? "Remote deletion is permanent, with no undo." : "Only these selected items will be moved to the Mac's Trash."))
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { model.errorMessage != nil || model.local.errorMessage != nil || model.phone.errorMessage != nil || model.formatter.errorMessage != nil }, set: { if !$0 { clearErrors() } })
    }
    private func clearErrors() { model.errorMessage = nil; model.local.errorMessage = nil; model.phone.errorMessage = nil; model.formatter.errorMessage = nil }
    private func currentPath(_ left: Bool) -> String { model.endpoint(left).isPhone ? model.phone.remotePath : model.folder(left).path }
    private func askFolder(_ left: Bool) { newFolder = FolderAction(left: left, endpoint: model.endpoint(left), parent: currentPath(left)) }
    private func askRemoval(_ left: Bool) {
        let files = model.selectedFiles(left: left)
        if !files.isEmpty { removal = RemovalAction(left: left, endpoint: model.endpoint(left), parent: currentPath(left), files: files) }
    }
    private func copyTitle(_ left: Bool) -> String {
        let queued = model.phone.transferring || model.phone.queuePaused
        return left ? (queued ? "Add to queue →" : "Copy selected to right →") : (queued ? "← Add to queue" : "← Copy selected to left")
    }

    private func pane(left: Bool) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(left ? "LEFT STORAGE" : "RIGHT STORAGE").font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(SkiffPalette.cyan)
                Spacer()
                storageMenu(left: left)
            }.padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 6)
            if model.endpoint(left).isPhone {
                WorkspaceRemotePane(workspace: model, phone: model.phone, local: model.local, left: left,
                                    copyTitle: copyTitle(left), newFolder: { askFolder(left) }, remove: { askRemoval(left) })
            } else {
                LocalCopyPane(model: model.local, left: left, copyAction: { model.copy(fromLeft: left) },
                              navigateAction: { model.navigateLocal($0, left: left) }, chooseFolderAction: { model.chooseFolder(left: left) },
                              refreshAction: { model.refreshLocalPanes() }, copyTitle: copyTitle(left), copyAllowed: model.canCopy(fromLeft: left), showDriveMenu: false,
                              dragAction: { model.dragProvider($0, left: left) }, dropAction: { model.acceptDrop($0, left: left, into: $1) })
                HStack {
                    Button("New folder", systemImage: "folder.badge.plus") { askFolder(left) }
                    Button("Trash", systemImage: "trash", role: .destructive) { askRemoval(left) }.disabled(model.selectedFiles(left: left).isEmpty)
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.open(model.folder(left)) }
                }.disabled(!model.canChangeStorage || !model.available(model.endpoint(left), left: left)).padding(.horizontal, 18).padding(.bottom, 12)
            }
        }.frame(maxWidth: .infinity).modifier(SkiffPanel()).disabled(!model.canBrowse)
    }

    private func storageMenu(left: Bool) -> some View {
        Menu {
            Button("This Mac / local folder") { model.chooseMac(left: left) }
            Button("Choose a folder...") { model.chooseFolder(left: left) }
            Divider()
            ForEach(model.volumes) { volume in Button(volume.displayName) { model.chooseDrive(volume, left: left) } }
            if model.volumes.isEmpty { Text("No identified external drives connected") }
            Divider()
            ForEach(model.usbPhones) { phone in
                Button("USB: \(phone.name)") { Task { await model.choosePhone(phone, left: left) } }
                    .disabled(model.endpoint(!left).isPhone)
            }
            if model.usbPhones.isEmpty { Text("No authorized USB phones connected") }
            if model.phone.connectionMode == "Network", !model.phone.serial.isEmpty {
                Button("Last paired: \(model.phone.phones.first?.name ?? "network device")") {
                    Task { await model.pairNetwork(model.phone.adb, left: left) }
                }.disabled(model.endpoint(!left).isPhone)
            }
            Button("Pair a network device...") { pairingSide = left; computers = true }.disabled(model.endpoint(!left).isPhone)
            Text("A phone can occupy one pane. Use Swap sides to move it.")
        } label: { Label(model.endpoint(left).title, systemImage: model.endpoint(left).isPhone ? "iphone" : "externaldrive") }
        .menuStyle(.borderlessButton).fixedSize().disabled(!model.canChangeStorage)
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(model.phone.queuedJobs.count) waiting\(model.phone.queuePaused ? " - paused" : "")").font(.callout)
                Spacer()
                if model.phone.queuePaused { Button("Resume queue") { model.phone.resumeQueue() }.disabled(model.busy) }
                Button("Clear waiting") { model.phone.clearQueue() }
            }
            ScrollView {
                ForEach(model.phone.queuedJobs) { job in
                    HStack {
                        Text(job.title + " → " + job.target).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { model.phone.removeQueuedJob(job.id) } label: { Image(systemName: "xmark.circle") }
                            .accessibilityLabel("Remove waiting copy")
                    }.font(.caption)
                }
            }.frame(maxHeight: 65)
        }
    }
}

@MainActor
private struct WorkspaceRemotePane: View {
    @ObservedObject var workspace: WorkspaceModel
    @ObservedObject var phone: BridgeModel
    @ObservedObject var local: LocalCopyModel
    let left: Bool
    let copyTitle: String
    let newFolder: () -> Void
    let remove: () -> Void
    private var grid: Binding<Bool> { left ? $local.leftGrid : $local.rightGrid }
    private var available: Bool { workspace.available(workspace.endpoint(left), left: left) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(phone.peerIsComputer ? "Paired computer" : "Phone storage", systemImage: phone.peerIsComputer ? "laptopcomputer" : "iphone").font(.title3.bold())
            HStack {
                Button { phone.navigate((phone.remotePath as NSString).deletingLastPathComponent) } label: { Image(systemName: "arrow.up") }
                    .disabled(phone.remotePath == phone.storageRoot).help("Parent folder").accessibilityLabel("Parent folder")
                Text(phone.remoteDisplayPath).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 0)
                Button { phone.navigate(phone.remotePath) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh phone folder").accessibilityLabel("Refresh phone folder")
            }
            Picker("Phone storage", selection: $phone.selectedStorage) {
                ForEach(phone.storages) { Text($0.name).tag($0.id) }
            }.onChange(of: phone.selectedStorage) { phone.switchStorage() }
            Picker("Pane view", selection: grid) {
                Label("List", systemImage: "list.bullet").tag(false)
                Label("Grid", systemImage: "square.grid.2x2").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 150).accessibilityLabel("Phone pane view")
            if !available { Text("This selected phone disconnected. No other phone was substituted.").font(.caption).foregroundStyle(.red) }
            if phone.browsingPhone { Text("Loading phone folder...").font(.caption) }
            if let error = phone.browseError { Text(error).font(.caption).foregroundStyle(.red).lineLimit(2) }
            Group {
                if grid.wrappedValue {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 150))], spacing: 12) {
                            ForEach(available ? phone.files : []) { file in tile(file) }
                        }.padding(10)
                    }.background(.background)
                } else {
                    List(selection: $phone.selection) {
                        ForEach(available ? phone.files : []) { file in
                            HStack {
                                Image(systemName: file.isDirectory ? "folder.fill" : "doc").foregroundStyle(file.isDirectory ? Color.blue : Color.secondary)
                                Text(file.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if file.isDirectory { Button("Open") { phone.navigate(file.path) }.buttonStyle(.borderless) }
                            }
                            .contentShape(Rectangle())
                            .simultaneousGesture(TapGesture(count: 2).onEnded { if file.isDirectory { phone.navigate(file.path) } })
                            .tag(file.path)
                                .onDrag { workspace.dragProvider(file, left: left) }
                                .onDrop(of: [workspaceDragType, .fileURL], isTargeted: nil) { providers in
                                    guard file.isDirectory else { return false }
                                    return workspace.acceptDrop(providers, left: left, into: file)
                                }
                        }
                    }
                }
            }.scrollContentBackground(.hidden).background(SkiffPalette.recessed, in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: .infinity, maxHeight: .infinity).disabled(phone.browsingPhone || !available)
                .onDrop(of: [workspaceDragType, .fileURL], isTargeted: nil) { workspace.acceptDrop($0, left: left) }
            HStack(spacing: 6) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(phone.phoneSelectionSize).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 0)
                Button { phone.updateSelectionSize(phone: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .disabled(phone.selection.isEmpty || !available)
                    .help("Recalculate selected size").accessibilityLabel("Recalculate selected size")
            }
            .help("Size of selected file contents, including files inside folders. Multiple selections show a combined total. Sizes can change while files are being copied.")
            HStack {
                Button("New folder", systemImage: "folder.badge.plus", action: newFolder).disabled(!phone.peerCanWrite)
                Button("Delete", systemImage: "trash", role: .destructive, action: remove).disabled(phone.selection.isEmpty || !phone.peerCanDelete)
            }.disabled(!workspace.canChangeStorage || !available)
            Button(copyTitle) { workspace.copy(fromLeft: left) }.buttonStyle(SkiffPrimaryButtonStyle())
                .disabled(!workspace.canCopy(fromLeft: left)).frame(maxWidth: .infinity)
        }.padding(18)
    }

    @ViewBuilder
    private func tile(_ file: PhoneFile) -> some View {
        let selected = phone.selection.contains(file.path)
        let content = Button {
            workspace.selectRemote(file, extending: NSEvent.modifierFlags.contains(.shift), toggling: NSEvent.modifierFlags.contains(.command))
        } label: {
            VStack(spacing: 8) {
                Image(systemName: file.isDirectory ? "folder.fill" : "doc.fill").font(.system(size: 36)).foregroundStyle(file.isDirectory ? Color.blue : Color.secondary)
                Text(file.name).font(.callout).lineLimit(2).multilineTextAlignment(.center).frame(height: 34, alignment: .top)
            }.padding(10).frame(maxWidth: .infinity)
                .background(selected ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) { if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor).padding(6).accessibilityHidden(true) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .onDrag { workspace.dragProvider(file, left: left) }
            .onDrop(of: [workspaceDragType, .fileURL], isTargeted: nil) { providers in
                guard file.isDirectory else { return false }
                return workspace.acceptDrop(providers, left: left, into: file)
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded { if file.isDirectory { phone.navigate(file.path) } })
            .accessibilityLabel(file.name + (file.isDirectory ? ", folder" : ", file"))
            .accessibilityValue(selected ? "Selected" : "Not selected")
        if file.isDirectory { content.accessibilityAction(named: "Open folder") { phone.navigate(file.path) } }
        else { content }
    }
}

private struct WorkspaceFolderDialog: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    let parent: String
    let create: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New folder").font(.title2.bold())
            Text(parent).font(.caption).textSelection(.enabled).lineLimit(2)
            TextField("Folder name", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create") { create(name); dismiss() }.disabled((try? validatedFolderName(name)) == nil)
            }
        }.padding(24).frame(width: 420)
    }
}

@MainActor
private struct VolumeFormatDialog: View {
    @ObservedObject var workspace: WorkspaceModel
    let volume: FormatVolume
    @Environment(\.dismiss) private var dismiss
    @State private var filesystem = VolumeFilesystem.exFAT
    @State private var name = "SKIFF"
    @State private var confirmation = ""
    @State private var finalPrompt = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Format external USB volume", systemImage: "exclamationmark.triangle.fill").font(.title2.bold())
            Text("ALL FILES ON THIS VOLUME WILL BE ERASED. Back up anything you need first. There is no undo.").font(.headline)
            Text("Development feature: policy tests passed, but physical formatting is not yet validated. Use only backed-up, non-critical media.")
                .font(.callout).foregroundStyle(.secondary)
            Text("\(volume.name)\n\(volume.mountPoint)\nDevice: \(volume.deviceIdentifier) - \(ByteCountFormatter.string(fromByteCount: volume.size, countStyle: .file))")
                .textSelection(.enabled)
            Text("Only this volume is formatted; other partitions are not repartitioned. This is not a secure data wipe.").font(.caption).foregroundStyle(.secondary)
            Picker("New format", selection: $filesystem) { ForEach(VolumeFilesystem.allCases) { Text($0.rawValue).tag($0) } }
            Text(filesystem == .exFAT ? "ExFAT supports large files on modern Mac/Windows systems. Android support depends on the device." : "FAT32 is broadly compatible but cannot store a single file of 4 GiB or larger.").font(.caption)
            TextField("New volume name", text: $name).textFieldStyle(.roundedBorder).onChange(of: name) { name = name.uppercased() }
            Text("Use up to 11 uppercase letters/digits, spaces, hyphens or underscores; no leading hyphen.").font(.caption).foregroundStyle(.secondary)
            Text("Type exactly: \(volume.confirmation)").font(.headline).textSelection(.enabled)
            TextField(volume.confirmation, text: $confirmation).textFieldStyle(.roundedBorder)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Continue to erase confirmation...") { finalPrompt = true }
                    .disabled(confirmation != volume.confirmation || !VolumeFormatRequest.validName(name) || !workspace.canChangeStorage)
            }
        }.padding(24).frame(width: 560)
        .alert("Erase \(volume.name)?", isPresented: $finalPrompt) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Erase selected volume", role: .destructive) {
                do {
                    let request = try VolumeFormatRequest(volume: volume, filesystem: filesystem, name: name, confirmation: confirmation)
                    guard workspace.canChangeStorage else { throw BridgeError.message("A copy started. Finish it before formatting.") }
                    workspace.lastOperation = "format"
                    if workspace.formatter.start(request) { dismiss() }
                    else { error = workspace.formatter.errorMessage; workspace.formatter.errorMessage = nil }
                } catch { self.error = error.localizedDescription }
            }.keyboardShortcut(nil as KeyboardShortcut?)
        } message: { Text("Every file on \(volume.deviceIdentifier) will be erased and replaced with a new \(filesystem.rawValue) volume named \(name). Do not unplug the drive. This is separate from copying files.") }
        .alert("Format not started", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }
}
