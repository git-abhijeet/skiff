import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
struct LocalCopyView: View {
    @StateObject private var model: LocalCopyModel

    init(model: LocalCopyModel? = nil) {
        _model = StateObject(wrappedValue: model ?? LocalCopyModel())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Mac & USB drives", systemImage: "externaldrive.connected.to.line.below")
                    .font(.title2.bold())
                Spacer()
                Text("Copy either way. No phone needed.").foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            HStack(spacing: 0) {
                LocalCopyPane(model: model, left: true)
                Divider()
                LocalCopyPane(model: model, left: false)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if model.transferComplete {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    Text(model.status).font(.callout).textSelection(.enabled).lineLimit(3)
                    Spacer()
                    if model.busy { Button("Cancel", role: .destructive) { model.cancel() } }
                }
                if model.busy || model.transferComplete {
                    if let progress = model.progress {
                        ProgressView(value: progress)
                        Text("\(Int(progress * 100))%\(model.transferComplete ? " - verified" : " copied; verification follows")")
                            .font(.caption).monospacedDigit()
                    } else { ProgressView().progressViewStyle(.linear) }
                    if let speed = model.speedMBps {
                        Text(String(format: "Average rate: %.1f MB/s", speed)).font(.caption).foregroundStyle(.secondary)
                            .help("Average copied bytes per second since scanning began. SHA-256 verification adds disk reads.")
                    }
                }
                Text("Copy only - originals are kept. Existing destination names are never overwritten.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }
        .frame(minWidth: 920, minHeight: 620)
        .onAppear { model.refreshVolumes(); model.refresh(left: true); model.refresh(left: false) }
        .alert("Copy needs attention", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

@MainActor
struct LocalCopyPane: View {
    @ObservedObject var model: LocalCopyModel
    let left: Bool
    var copyAction: (() -> Void)? = nil
    var navigateAction: ((URL) -> Void)? = nil
    var chooseFolderAction: (() -> Void)? = nil
    var refreshAction: (() -> Void)? = nil
    var copyTitle: String? = nil
    var copyAllowed: Bool? = nil
    var showDriveMenu = true
    var dragAction: ((PhoneFile) -> NSItemProvider)? = nil
    var dropAction: (([NSItemProvider], PhoneFile?) -> Bool)? = nil

    private var folder: URL { left ? model.leftFolder : model.rightFolder }
    private var files: [PhoneFile] { left ? model.leftFiles : model.rightFiles }
    private var selected: Binding<Set<String>> { left ? $model.leftSelection : $model.rightSelection }
    private var grid: Binding<Bool> { left ? $model.leftGrid : $model.rightGrid }
    private var error: String? { left ? model.leftError : model.rightError }
    private var volume: URL? {
        model.mountedVolumes.first { folder.path == $0.path || folder.path.hasPrefix($0.path + "/") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(volume == nil ? "Laptop folder" : "USB / external drive", systemImage: volume == nil ? "laptopcomputer" : "externaldrive")
                    .font(.title3.bold())
                Spacer()
                Button("Choose folder...") { if let chooseFolderAction { chooseFolderAction() } else { model.chooseFolder(left: left) } }
            }
            HStack(spacing: 8) {
                Button { navigate(folder.deletingLastPathComponent()) } label: { Image(systemName: "arrow.up") }
                    .disabled(folder.path == "/").help("Parent folder").accessibilityLabel("Parent folder")
                Text(folder.path).font(.system(.caption, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 0)
                Button { if let refreshAction { refreshAction() } else { model.refresh(left: left) } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh this folder").accessibilityLabel("Refresh this folder")
            }
            HStack(spacing: 12) {
                Button("Home") { navigate(FileManager.default.homeDirectoryForCurrentUser) }
                Button("Downloads") { navigate(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")) }
                if showDriveMenu { Menu {
                    if model.mountedVolumes.isEmpty { Text("No external drives detected") }
                    ForEach(model.mountedVolumes, id: \.path) { drive in
                        Button(drive.lastPathComponent) { navigate(drive) }
                    }
                    Divider()
                    Button("Refresh drives") { model.refreshVolumes() }
                } label: { Label("External drives", systemImage: "externaldrive") } }
                Spacer(minLength: 0)
                if !showDriveMenu { layoutPicker }
            }.buttonStyle(.borderless)
            if showDriveMenu { layoutPicker }
            if let error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3) }
            fileBrowser.scrollContentBackground(.hidden).background(SkiffPalette.recessed, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                if files.isEmpty && error == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "tray").font(.system(size: 34, weight: .light)).foregroundStyle(SkiffPalette.cyan.opacity(0.6))
                        Text("This folder is empty").font(.headline)
                        Text("Choose a folder or external drive above.").font(.caption).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center).allowsHitTesting(false)
                }
            }
            .frame(maxHeight: .infinity)
            HStack {
                Text("\(files.count) items - \(selected.wrappedValue.count) selected").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(left ? "Left side" : "Right side").font(.caption).foregroundStyle(.secondary)
            }
            selectionSizeFooter
            Button(copyTitle ?? (left ? "Copy selected to right →" : "← Copy selected to left")) { if let copyAction { copyAction() } else { model.copySelected(fromLeft: left) } }
                .buttonStyle(SkiffPrimaryButtonStyle())
                .disabled(copyAllowed.map { !$0 } ?? (selected.wrappedValue.isEmpty || error != nil))
                .frame(maxWidth: .infinity)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .disabled(model.busy)
    }

    private var selectionSize: String { left ? model.leftSelectionSize : model.rightSelectionSize }

    private var layoutPicker: some View {
        Picker(left ? "Left pane view" : "Right pane view", selection: grid) {
            Label("List", systemImage: "list.bullet").tag(false)
            Label("Grid", systemImage: "square.grid.2x2").tag(true)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 130)
            .accessibilityLabel(left ? "Left pane view" : "Right pane view")
            .help("Switch this pane between List and Grid. Its preference is remembered.")
    }

    private var selectionSizeFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            Text(selectionSize).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength: 0)
            Button { model.updateSelectionSize(left: left) } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .disabled(selected.wrappedValue.isEmpty)
                .help("Recalculate selected size").accessibilityLabel("Recalculate selected size")
        }
        .help("Size of selected file contents, including files inside folders. Multiple selections show a combined total. Sizes can change while files are being copied.")
    }

    private var fileBrowser: some View {
        Group {
            if grid.wrappedValue {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 150))], spacing: 12) {
                        ForEach(files) { file in gridTile(file) }
                    }.padding(10)
                }.background(.background)
            } else {
                List(selection: selected) {
                    ForEach(files) { file in
                        HStack(spacing: 8) {
                            Image(systemName: file.isDirectory ? "folder.fill" : "doc")
                                .foregroundStyle(file.isDirectory ? Color.blue : Color.secondary)
                            Text(file.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            if file.isDirectory {
                                Button("Open") { navigate(URL(fileURLWithPath: file.path)) }
                                    .buttonStyle(.borderless)
                            }
                        }
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            if file.isDirectory { navigate(URL(fileURLWithPath: file.path)) }
                        })
                        .tag(file.path)
                        .onDrag { dragAction?(file) ?? NSItemProvider() }
                        .onDrop(of: [workspaceDragType, .fileURL], isTargeted: nil) { providers in
                            guard file.isDirectory else { return false }
                            return dropAction?(providers, file) ?? false
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [workspaceDragType, .fileURL], isTargeted: nil) { dropAction?($0, nil) ?? false }
    }

    @ViewBuilder
    private func gridTile(_ file: PhoneFile) -> some View {
        let isSelected = selected.wrappedValue.contains(file.path)
        let tile = Button {
            let modifiers = NSEvent.modifierFlags
            model.selectGridItem(file, left: left, extending: modifiers.contains(.shift), toggling: modifiers.contains(.command))
        } label: {
            VStack(spacing: 8) {
                Image(systemName: file.isDirectory ? "folder.fill" : "doc.fill")
                    .font(.system(size: 36)).foregroundStyle(file.isDirectory ? Color.blue : Color.secondary)
                Text(file.name).font(.callout).lineLimit(2).multilineTextAlignment(.center)
                    .frame(height: 34, alignment: .top)
            }
            .padding(10).frame(maxWidth: .infinity)
            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                        .padding(6).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onDrag { dragAction?(file) ?? NSItemProvider() }
        .onDrop(of: [workspaceDragType, .fileURL], isTargeted: nil) { providers in
            guard file.isDirectory else { return false }
            return dropAction?(providers, file) ?? false
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            if file.isDirectory { navigate(URL(fileURLWithPath: file.path)) }
        })
        .accessibilityLabel(file.name + (file.isDirectory ? ", folder" : ", file"))
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(file.name + " - Command-click or Shift-click to select multiple items. Double-click folders to open.")
        if file.isDirectory {
            tile.accessibilityAction(named: "Open folder") { navigate(URL(fileURLWithPath: file.path)) }
        } else { tile }
    }

    private func navigate(_ url: URL) {
        if let navigateAction { navigateAction(url) } else { model.navigate(url, left: left) }
    }
}
