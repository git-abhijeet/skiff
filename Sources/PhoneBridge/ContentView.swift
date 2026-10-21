import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var model: BridgeModel

    init(model: BridgeModel? = nil) {
        _model = StateObject(wrappedValue: model ?? BridgeModel())
    }
    @StateObject private var sharing = ComputerSharingModel()
    @State private var showComputers = false
    @State private var showSetup = false
    @State private var showWireless = false
    @State private var macTargeted = false
    @State private var phoneTargeted = false
    @AppStorage("macGridView") private var macGrid = false
    @AppStorage("phoneGridView") private var phoneGrid = false
    @State private var macAnchor: String?
    @State private var phoneAnchor: String?
    @State private var deletion: DeletionRequest?
    @State private var newFolder: FolderRequest?
    private struct FolderRequest: Identifiable {
        let id = UUID()
        let phone: Bool
        let parent: String
        let device: String
    }
    private struct DeletionRequest: Identifiable {
        let id = UUID()
        let phone: Bool
        let entries: [PhoneFile]
        let device: String
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("PhoneBridge", systemImage: "externaldrive.connected.to.line.below").font(.title2.bold())
                Spacer()
                Text(model.transferring ? "Drag across to add to queue" : "Drag across to copy").foregroundStyle(.secondary)
                Text(model.connectionMode).font(.caption.bold()).padding(6).background(.quaternary, in: Capsule())
                Button("Wireless", systemImage: "wifi") { showWireless = true }.disabled(model.busy || !model.queuedJobs.isEmpty)
                Button("Computers", systemImage: "laptopcomputer") { showComputers = true }.disabled(model.busy || !model.queuedJobs.isEmpty)
                Button("USB setup", systemImage: "questionmark.circle") { showSetup = true }
                Button("Connect", systemImage: "arrow.triangle.2.circlepath") { model.connect() }.disabled(model.busy)
            }.padding(18)
            Divider()
            HStack(spacing: 0) {
                macPane.frame(maxWidth: .infinity)
                Divider()
                phonePane.frame(maxWidth: .infinity)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                if model.transferring || model.transferComplete {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: model.transferComplete ? "checkmark.circle.fill" : "arrow.left.arrow.right.circle.fill")
                                .foregroundStyle(model.transferComplete ? .green : .blue)
                                .symbolEffect(.pulse, options: .repeating, isActive: model.transferring)
                            Text(model.transferComplete ? "Copy complete" : model.transferName).font(.callout.weight(.medium)).lineLimit(1)
                            Spacer()
                            if model.transferCount > 1, !model.transferComplete {
                                Text("Item \(model.transferItem) of \(model.transferCount)").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(model.progress.map { "\(Int($0 * 100))%" } ?? "Preparing…")
                                .font(.system(.title3, design: .rounded).bold()).monospacedDigit()
                                .contentTransition(.numericText()).animation(.easeOut(duration: 0.18), value: model.progress)
                        }
                        HStack(spacing: 6) {
                            Image(systemName: "speedometer").foregroundStyle(.secondary)
                            Text(model.speedIsAverage ? "Average speed" : "Live speed")
                            Text(model.speedMBps.map { (model.speedIsAverage ? "" : "≈ ") + String(format: "%.1f MB/s", $0) } ?? (model.progress == nil ? "Measuring…" : "Waiting for speed…"))
                                .fontWeight(.semibold).monospacedDigit()
                        }.font(.callout)
                            .help("Live speed uses recent transfer progress and file size. Wireless reports bytes transferred; USB uses ADB percentage updates. Average speed is shown when the current item finishes.")
                        if let progress = model.progress {
                            ProgressView(value: progress).tint(model.transferComplete ? .green : .blue)
                                .animation(.easeOut(duration: 0.2), value: progress)
                        } else { ProgressView().progressViewStyle(.linear) }
                        if model.transferCount > 1, !model.transferComplete {
                            Text("Progress of the current file or folder").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
                HStack {
                    Text(model.status).font(.callout).textSelection(.enabled).lineLimit(2)
                    Spacer()
                    if model.transferring { Button("Cancel", role: .destructive) { model.cancel() } }
                }
                if !model.queuedJobs.isEmpty { queueView }
                DisclosureGroup("Transfer details") {
                    ScrollView { Text(model.activity.isEmpty ? "No transfers yet." : model.activity).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 90)
                }.font(.caption)
            }.padding(16)
        }
        .frame(minWidth: 920, minHeight: 620)
        .onAppear { model.connect() }
        .sheet(isPresented: $showComputers) { ComputerConnectionView(sharing: sharing, pair: { model.pairWireless($0) }) }
        .sheet(isPresented: $showWireless) {
            LaptopPairingView(pair: { model.pairWireless($0) }, useUSB: { model.useUSB() })
        }
        .sheet(item: $newFolder) { request in
            NewFolderDialog(phone: request.phone, parent: request.parent) { name in
                model.createFolder(named: name, phone: request.phone, parent: request.parent, device: request.device)
            }
        }
        .sheet(isPresented: $showSetup) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Connect your Android").font(.title.bold())
                Text("1. Enable Developer options on your phone, then turn on USB debugging.")
                Text("2. Connect a USB data cable. Unlock the phone and accept ‘Allow USB debugging?’ for this Mac.")
                Text("3. Click Connect. Browse your Mac on the left and your phone on the right.")
                Text("4. Drag files across, or select them and click Copy. The folder shown on the receiving side is the destination. You can also drop directly onto a folder.")
                Text("Files are copied, not moved. Existing names are protected. This copies shared files; chats and private app data need their own backups.").foregroundStyle(.secondary)
                Text("Turn USB debugging off when finished.").font(.callout)
                HStack { Spacer(); Button("Done") { showSetup = false }.keyboardShortcut(.defaultAction) }
            }.padding(28).frame(width: 540)
        }
        .alert("Action needs attention", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .alert(deletion?.phone == true ? "Permanently delete from phone?" : "Move to Trash?", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { request in
            Button("Cancel", role: .cancel) { deletion = nil }
            Button(request.phone ? "Delete permanently" : "Move to Trash", role: .destructive) {
                model.delete(entries: request.entries, phone: request.phone, device: request.device)
                deletion = nil
            }
        } message: { request in
            Text("\(request.entries.count) selected item(s): \(request.entries.prefix(3).map(\.name).joined(separator: ", "))\(request.entries.count > 3 ? "…" : "").\n" + (request.phone ? "Files and folder contents will be permanently deleted. There is no Trash or undo on the phone." : "Files and folder contents will move to your Mac’s Trash."))
        }
    }

    private var queueView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("\(model.queuedJobs.count) waiting\(model.queuePaused ? " · Paused" : "")", systemImage: "list.bullet.rectangle")
                    .font(.callout.weight(.medium))
                Spacer()
                if model.queuePaused {
                    Button("Resume queue") { model.resumeQueue() }.disabled(model.busy)
                }
                Button("Clear waiting") { model.clearQueue() }
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(model.queuedJobs) { job in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(job.title).lineLimit(1)
                                Text(job.target).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button { model.removeQueuedJob(job.id) } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.borderless).help("Remove this waiting copy")
                                .accessibilityLabel("Remove queued copy: " + job.title)
                        }.font(.caption)
                    }
                }
            }.frame(maxHeight: 80)
        }.padding(10).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private var macPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("My Mac", systemImage: "laptopcomputer").font(.title3.bold())
                Spacer()
                Button("Choose folder…") { model.chooseDestination() }.disabled(!model.canAddTransfer)
            }
            HStack(spacing: 8) {
                Button { model.navigateLocal(model.destination.deletingLastPathComponent()) } label: { Image(systemName: "arrow.up") }.help("Parent folder").disabled(!model.canAddTransfer || model.destination.path == "/")
                Button { model.navigateLocal(FileManager.default.homeDirectoryForCurrentUser) } label: { Image(systemName: "house") }.help("Home folder").disabled(!model.canAddTransfer)
                Text(model.destination.path).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 0)
                Button { model.refreshLocal() } label: { Image(systemName: "arrow.clockwise") }.help("Refresh Mac files").disabled(!model.canAddTransfer)
            }
            HStack(spacing: 16) {
                Button("Home") { model.navigateLocal(FileManager.default.homeDirectoryForCurrentUser) }
                Button("Downloads") { model.navigateLocal(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")) }
                Button("Documents") { model.navigateLocal(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")) }
                Spacer()
            }.buttonStyle(.borderless).disabled(!model.canAddTransfer).frame(height: 26)
            viewPicker(phone: false)
            fileBrowser(phone: false)
            selectionSize(phone: false)
            HStack {
                Text("\(model.localFiles.count) items").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("New folder", systemImage: "folder.badge.plus") {
                    newFolder = FolderRequest(phone: false, parent: model.destination.path, device: "")
                }.disabled(model.busy).help("Create a folder on your Mac")
                Button("Show in Finder") { NSWorkspace.shared.open(model.destination) }
            }
            HStack {
            Button("Trash", systemImage: "trash", role: .destructive) { requestDeletion(phone: false) }
                .disabled(model.busy || model.localSelection.isEmpty)
            Spacer()
            Button(model.transferring || model.queuePaused ? "Add to queue →" : (model.peerIsComputer ? "Copy to computer →" : "Copy selected to phone →")) { model.upload() }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canAddTransfer || model.serial.isEmpty || model.localSelection.isEmpty || !model.peerCanWrite)
                .help(model.peerCanWrite ? "Copy selected items to the connected device" : "Uploads are disabled by the sharing device")
                .frame(maxWidth: .infinity)
            }
        }.padding(18)
    }

    private var phonePane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(model.peerIsComputer ? "Other computer" : "My Phone", systemImage: model.peerIsComputer ? "laptopcomputer" : "iphone").font(.title3.bold())
                Spacer()
                if model.phones.count > 1 {
                    Picker("Phone", selection: $model.serial) {
                        ForEach(model.phones) { Text($0.name).tag($0.id) }
                    }.labelsHidden().disabled(model.busy).onChange(of: model.serial) { model.connect() }
                } else {
                    Text(model.phones.first?.name ?? "Not connected").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            HStack(spacing: 8) {
                Button { model.navigate((model.remotePath as NSString).deletingLastPathComponent) } label: { Image(systemName: "arrow.up") }.help("Parent folder").disabled(!model.canAddTransfer || model.remotePath == model.storageRoot || model.serial.isEmpty)
                Button { model.navigate(model.storageRoot) } label: { Image(systemName: "house") }.help("Selected storage home").disabled(!model.canAddTransfer || model.serial.isEmpty)
                Text(model.remoteDisplayPath).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 0)
                Button { model.navigate(model.remotePath) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh phone files").disabled(!model.canAddTransfer || model.serial.isEmpty)
            }
            Picker("Storage", selection: $model.selectedStorage) {
                ForEach(model.storages) { storage in Text(storage.name).tag(storage.id) }
            }.pickerStyle(.segmented).disabled(!model.canAddTransfer || model.serial.isEmpty).frame(height: 26)
                .onChange(of: model.selectedStorage) { model.switchStorage() }
            if model.browsingPhone { Text("Loading phone folder…").font(.caption).foregroundStyle(.secondary) }
            if let error = model.browseError { Text(error).font(.caption).foregroundStyle(.red).lineLimit(2) }
            viewPicker(phone: true)
            fileBrowser(phone: true)
            selectionSize(phone: true)
            HStack {
                Text("\(model.files.count) items").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("New folder", systemImage: "folder.badge.plus") {
                    newFolder = FolderRequest(phone: true, parent: model.remotePath, device: model.serial)
                }.disabled(model.busy || model.browsingPhone || model.serial.isEmpty || !model.peerCanWrite)
                    .help(model.peerCanWrite ? "Create a folder on the connected device" : "New folders are disabled by the sharing device")
                Text("Drop Mac files here").font(.caption).foregroundStyle(.secondary)
            }.frame(height: 22)
            HStack {
            Button("Delete", systemImage: "trash", role: .destructive) { requestDeletion(phone: true) }
                .disabled(model.busy || model.serial.isEmpty || model.selection.isEmpty || !model.peerCanDelete)
                .help(model.peerCanDelete ? "Permanently delete selected items" : "Permanent deletion is disabled by the sharing device")
            Spacer()
            Button(model.transferring || model.queuePaused ? "← Add to queue" : "← Copy selected to Mac") { model.download() }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canAddTransfer || model.browsingPhone || model.serial.isEmpty || model.selection.isEmpty)
                .frame(maxWidth: .infinity)
            }
        }.padding(18)
    }

    private func selectionSize(phone: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            Text(phone ? model.phoneSelectionSize : model.macSelectionSize)
                .font(.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength: 0)
            Button { model.updateSelectionSize(phone: phone) } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).help("Recalculate selected size")
                .disabled((phone ? model.selection : model.localSelection).isEmpty)
        }.frame(height: 24)
            .help("Size of selected file contents, including files inside folders. Multiple selections show a combined total. Sizes can change while files are being copied.")
    }

    private func viewPicker(phone: Bool) -> some View {
        Picker(phone ? "Phone view" : "Mac view", selection: phone ? $phoneGrid : $macGrid) {
            Label("List", systemImage: "list.bullet").tag(false)
            Label("Grid", systemImage: "square.grid.2x2").tag(true)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 150)
    }

    private func fileBrowser(phone: Bool) -> some View {
        let entries = phone ? model.files : model.localFiles
        let grid = phone ? phoneGrid : macGrid
        return Group {
            if grid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 150))], spacing: 12) {
                        ForEach(entries) { file in
                            fileCell(file, phone: phone, grid: true)
                        }
                    }.padding(10)
                }.background(.background)
            } else {
                List(selection: phone ? $model.selection : $model.localSelection) {
                    ForEach(entries) { file in
                        fileCell(file, phone: phone, grid: false).tag(file.path)
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(!model.canAddTransfer || (phone && model.browsingPhone))
            .overlay {
                if entries.isEmpty {
                    Text(phone && model.serial.isEmpty ? "Connect your phone to browse files" : "This folder is empty.\nDrop \(phone ? "Mac" : "phone") files here to copy them.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).stroke((phone ? phoneTargeted : macTargeted) ? Color.accentColor : Color.clear, lineWidth: 3).allowsHitTesting(false))
            .onDrop(of: phone ? [macDragType, .fileURL] : [phoneDragType], isTargeted: phone ? $phoneTargeted : $macTargeted) { providers in
                phone ? model.acceptMacDrop(providers, into: model.remotePath) : model.acceptPhoneDrop(providers, into: model.destination)
            }
    }

    private func fileCell(_ file: PhoneFile, phone: Bool, grid: Bool) -> some View {
        Group {
            if grid {
                gridTile(file, phone: phone)
            } else { fileRow(file, phone: phone) }
        }
        .onDrag { model.dragProvider(file, phone: phone) }
        .onDrop(of: phone ? [macDragType, .fileURL] : [phoneDragType], isTargeted: nil) { providers in
            guard file.isDirectory else { return false }
            return phone ? model.acceptMacDrop(providers, into: file.path) : model.acceptPhoneDrop(providers, into: URL(fileURLWithPath: file.path))
        }
    }

    private func gridTile(_ file: PhoneFile, phone: Bool) -> some View {
        let selected = (phone ? model.selection : model.localSelection).contains(file.path)
        let label = file.name + (file.isDirectory ? ", folder" : ", file")
        let traits: AccessibilityTraits = selected ? [.isSelected, .isButton] : .isButton
        let content = VStack(spacing: 8) {
            Image(systemName: file.isDirectory ? "folder.fill" : "doc.fill")
                .font(.system(size: 36)).foregroundStyle(file.isDirectory ? Color.blue : Color.secondary)
            Text(file.name).font(.callout).lineLimit(2).multilineTextAlignment(.center)
                .frame(height: 34, alignment: .top)
        }.padding(10).frame(maxWidth: .infinity)
            .background(selected ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2))
        return content.contentShape(Rectangle())
            .onTapGesture(count: 2) { open(file, phone: phone) }
            .onTapGesture { selectGrid(file, phone: phone) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(traits)
            .accessibilityAction { selectGrid(file, phone: phone) }
            .accessibilityAction(named: "Open") { open(file, phone: phone) }
            .help(file.name + " · Double-click to open. Command-click or Shift-click to select multiple items.")
    }

    private func selectGrid(_ file: PhoneFile, phone: Bool) {
        guard model.canAddTransfer else { return }
        let entries = phone ? model.files : model.localFiles
        var selected = phone ? model.selection : model.localSelection
        let anchor = phone ? phoneAnchor : macAnchor
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.shift), let anchor,
           let start = entries.firstIndex(where: { $0.path == anchor }),
           let end = entries.firstIndex(of: file) {
            let range = Set(entries[min(start, end)...max(start, end)].map(\.path))
            selected = modifiers.contains(.command) ? selected.union(range) : range
        } else if modifiers.contains(.command) {
            if selected.contains(file.path) { selected.remove(file.path) } else { selected.insert(file.path) }
        } else { selected = [file.path] }
        if phone {
            model.selection = selected
            if !modifiers.contains(.shift) { phoneAnchor = file.path }
        } else {
            model.localSelection = selected
            if !modifiers.contains(.shift) { macAnchor = file.path }
        }
    }

    private func requestDeletion(phone: Bool) {
        let selected = phone ? model.selection : model.localSelection
        let entries = (phone ? model.files : model.localFiles).filter { selected.contains($0.path) }
        guard !model.busy, !entries.isEmpty else { return }
        deletion = DeletionRequest(phone: phone, entries: entries, device: model.serial)
    }

    private func fileRow(_ file: PhoneFile, phone: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: file.isDirectory ? "folder.fill" : "doc").foregroundStyle(file.isDirectory ? .blue : .secondary)
            Text(file.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if file.isDirectory {
                Button("Open") { open(file, phone: phone) }.buttonStyle(.borderless).disabled(!model.canAddTransfer || (phone && model.browsingPhone))
            }
        }.padding(.vertical, 4).contentShape(Rectangle())
            .onTapGesture(count: 2) { open(file, phone: phone) }
    }

    private func open(_ file: PhoneFile, phone: Bool) {
        guard model.canAddTransfer, !phone || !model.browsingPhone else { return }
        if file.isDirectory {
            if phone { model.navigate(file.path) } else { model.navigateLocal(URL(fileURLWithPath: file.path)) }
        } else if !phone { NSWorkspace.shared.open(URL(fileURLWithPath: file.path)) }
    }
}

private struct NewFolderDialog: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool
    let phone: Bool
    let parent: String
    let create: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(phone ? "New folder on phone" : "New folder on Mac").font(.title2.bold())
            Text(parent).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            TextField("Folder name", text: $name).textFieldStyle(.roundedBorder).focused($focused)
            if !name.isEmpty, (try? validatedFolderName(name)) == nil {
                Text("Use a name without slashes or control characters, up to 255 bytes.").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { dismiss(); create(name) }.keyboardShortcut(.defaultAction)
                    .disabled((try? validatedFolderName(name)) == nil)
            }
        }.padding(24).frame(width: 420).onAppear { focused = true }
    }
}
