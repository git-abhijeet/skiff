import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

enum MobilePalette {
    static let background = Color(red: 0.031, green: 0.055, blue: 0.110)
    static let surface = Color(red: 0.071, green: 0.114, blue: 0.188)
    static let border = Color(red: 0.145, green: 0.208, blue: 0.310)
    static let blue = Color(red: 0.192, green: 0.451, blue: 1)
    static let cyan = Color(red: 0.369, green: 0.831, blue: 1)
}

private struct MobilePrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity).padding(15)
            .foregroundStyle(enabled ? Color.white : Color.secondary)
            .background(enabled ? MobilePalette.blue.opacity(configuration.isPressed ? 0.75 : 1) : MobilePalette.border, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct MobileView: View {
    private enum Screen: Hashable { case connect, send, receive, saved }
    @StateObject private var model = MobileModel()
    @State private var screen = Screen.connect
    @State private var scanning = false
    @State private var importing = false
    @State private var photos: [PhotosPickerItem] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $screen) {
            home.tabItem { Label("Connect", systemImage: "link") }.tag(Screen.connect)
            send.tabItem { Label("Send", systemImage: "arrow.up.right") }.tag(Screen.send)
            receive.tabItem { Label("Receive", systemImage: "arrow.down.left") }.tag(Screen.receive)
            saved.tabItem { Label("Saved", systemImage: "tray.full") }.tag(Screen.saved)
        }
        .tint(MobilePalette.blue).preferredColorScheme(.dark)
        .toolbarBackground(MobilePalette.background, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .sheet(isPresented: $scanning) {
            NavigationStack {
                QRScanner { value in scanning = false; model.connect(value) }
                    .navigationTitle("Scan a Skiff QR").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { scanning = false } } }
            }.tint(MobilePalette.cyan).preferredColorScheme(.dark)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files): model.importFiles(files)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .onChange(of: photos) { items in if !items.isEmpty { model.importPhotos(items); photos = [] } }
        .onOpenURL { model.connect($0.absoluteString) }
        .onChange(of: model.info?.name) { name in if name != nil { screen = .receive } }
        .onChange(of: scenePhase) { phase in if phase == .background && model.busy { model.cancel() } }
        .alert("Action needs attention", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    private var home: some View {
        page("Skiff") {
            HStack(spacing: 13) {
                Image("BrandMark").resizable().frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 13)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skiff").font(.title2.bold())
                    Text("LOCAL FILE TRANSFER").font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "shield.lefthalf.filled").foregroundStyle(MobilePalette.cyan).padding(12).background(MobilePalette.cyan.opacity(0.1), in: Circle())
            }
            Text("Move files.\nStay in control.").font(.largeTitle.bold()).padding(.top, 12)
            Text("Your phone. Your computer. No cloud in between.").foregroundStyle(.secondary)
            if let info = model.info {
                card {
                    eyebrow("CONNECTED DEVICE")
                    Label(info.name, systemImage: "lock.shield").font(.title3.bold())
                    Text("Choose Send for your iPhone files, or Receive to browse the paired device.").font(.callout).foregroundStyle(.secondary)
                    Button("Open workspace") { screen = .receive }.buttonStyle(MobilePrimaryButton())
                    Button("Disconnect", role: .destructive) { model.disconnect() }.disabled(model.busy)
                }
            } else {
                card {
                    eyebrow("01 / CONNECT PRIVATELY")
                    Text("Pick the other device.").font(.title2.bold())
                    Text("On Android, choose Receive files. On Mac or Windows, share a folder. Join the same Wi-Fi and scan its Skiff QR.").font(.callout).foregroundStyle(.secondary)
                    Button { scanning = true } label: { Label("Scan QR to connect", systemImage: "qrcode.viewfinder") }
                        .buttonStyle(MobilePrimaryButton()).disabled(model.busy)
                    DisclosureGroup("Use a private pairing link") {
                        VStack(spacing: 12) {
                            TextField("skiff://pair?…", text: $model.link)
                                .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                                .padding(12).background(MobilePalette.background, in: RoundedRectangle(cornerRadius: 10))
                            Button("Connect device") { model.connect() }.buttonStyle(MobilePrimaryButton()).disabled(model.busy || model.link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }.padding(.top, 10)
                    }.font(.callout)
                }
            }
            card {
                Label("Local by design", systemImage: "network").font(.headline)
                Text("Copies are certificate-pinned and SHA-256 verified. Originals stay where they are, and existing destination names are never overwritten.").font(.callout).foregroundStyle(.secondary)
                Text("Keep both apps open during transfers. iPhone hosting is not available in this development build.").font(.caption).foregroundStyle(.secondary)
            }
            Text(model.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private var send: some View {
        page("Send from iPhone") {
            Text("Choose what\nmoves next.").font(.largeTitle.bold())
            card {
                eyebrow("01 / ADD FILES")
                Button { importing = true } label: { Label("Import from Files", systemImage: "folder.badge.plus") }.buttonStyle(MobilePrimaryButton())
                PhotosPicker(selection: $photos, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                    Label("Import photos & videos", systemImage: "photo.on.rectangle")
                }.buttonStyle(.bordered).controlSize(.large)
                Text("Selected items are copied into Skiff’s Outbox. Photos stored in iCloud may need downloading first.").font(.caption).foregroundStyle(.secondary)
            }.disabled(model.busy)
            card {
                eyebrow("02 / READY TO SEND")
                if model.imports.isEmpty {
                    Label("Your Outbox is empty", systemImage: "tray").font(.headline)
                    Text("Add files above, then select the ones you want to send.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.imports, id: \.self) { file in
                    Button {
                        if model.selectedImports.contains(file) { model.selectedImports.remove(file) }
                        else { model.selectedImports.insert(file) }
                    } label: {
                        fileRow(file.lastPathComponent, symbol: "doc", selected: model.selectedImports.contains(file))
                    }.buttonStyle(.plain).accessibilityValue(model.selectedImports.contains(file) ? "Selected" : "Not selected")
                }
                if model.info != nil {
                    Text("Destination: \(model.path)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("Browse a folder in Receive to change this destination.").font(.caption).foregroundStyle(.secondary)
                } else { Button("Connect a device first") { screen = .connect } }
                Button { model.sendSelected() } label: { Label("Send \(model.selectedImports.count) selected", systemImage: "arrow.up.right") }
                    .buttonStyle(MobilePrimaryButton()).disabled(model.info?.allowsUploads != true || model.selectedImports.isEmpty)
                if model.info?.allowsUploads == false { Text("The paired device has disabled uploads. Change its sharing permissions and pair again.").font(.caption).foregroundStyle(.orange) }
            }.disabled(model.busy)
        }
    }

    private var receive: some View {
        NavigationStack {
            List {
                if let info = model.info {
                    Section {
                        Label(info.name, systemImage: "lock.shield").font(.headline)
                        Picker("Shared storage", selection: Binding(get: { model.storage }, set: { model.browse($0, root: $0) })) {
                            ForEach(info.storages, id: \.path) { Text($0.name).tag($0.path) }
                        }
                        Text(model.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        HStack {
                            Button { model.browse((model.path as NSString).deletingLastPathComponent) } label: { Label("Up", systemImage: "arrow.up") }.disabled(model.path == model.storage)
                            Spacer()
                            Button { model.browse(model.path) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        }.buttonStyle(.borderless)
                    }.listRowBackground(MobilePalette.surface).disabled(model.busy)
                    Section {
                        if model.entries.isEmpty { Label("This folder is empty", systemImage: "tray").foregroundStyle(.secondary) }
                        ForEach(model.entries) { entry in
                            Button {
                                if entry.directory { model.browse(entry.path) }
                                else if model.selection.contains(entry.path) { model.selection.remove(entry.path) }
                                else { model.selection.insert(entry.path) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: entry.directory ? "folder.fill" : "doc").foregroundStyle(MobilePalette.cyan).frame(width: 26)
                                    Text(entry.name).foregroundStyle(.primary).lineLimit(2)
                                    Spacer()
                                    if model.selection.contains(entry.path) { Image(systemName: "checkmark.circle.fill").foregroundStyle(MobilePalette.cyan) }
                                    else if entry.directory { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                                }.padding(.vertical, 8)
                            }.buttonStyle(.plain).accessibilityValue(model.selection.contains(entry.path) ? "Selected" : entry.directory ? "Folder" : "Not selected")
                        }
                    } header: { Text("Choose files") } footer: { Text("Tap a folder to open it. Select individual files to receive. Existing files are never overwritten.") }
                    .listRowBackground(MobilePalette.surface).disabled(model.busy)
                    Section {
                        Button { model.receiveSelected() } label: { Label("Receive \(model.selection.count) selected", systemImage: "arrow.down.left") }
                            .buttonStyle(MobilePrimaryButton()).disabled(model.busy || model.selection.isEmpty)
                        Text("Saved to Files → On My iPhone → Skiff → Received.").font(.caption).foregroundStyle(.secondary)
                    }.listRowBackground(MobilePalette.surface)
                } else {
                    Section {
                        Label("No device connected", systemImage: "laptopcomputer.and.iphone").font(.headline)
                        Text("Pair with a sharing device to browse and receive its files.").foregroundStyle(.secondary)
                        Button("Connect a device") { screen = .connect }.buttonStyle(MobilePrimaryButton())
                    }.listRowBackground(MobilePalette.surface)
                }
            }
            .scrollContentBackground(.hidden).background(MobilePalette.background)
            .navigationTitle("Receive files").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { if model.busy { transferBar } }
        }
    }

    private var saved: some View {
        NavigationStack {
            List {
                Section {
                    if model.received.isEmpty {
                        Label("Your received files appear here", systemImage: "tray").font(.headline)
                        Text("Open or save verified copies with the share button.").foregroundStyle(.secondary)
                    }
                    ForEach(model.received, id: \.self) { file in ShareLink(item: file) { Label(file.lastPathComponent, systemImage: "square.and.arrow.up").padding(.vertical, 6) } }
                } header: { Text("\(model.received.count) received files") }.listRowBackground(MobilePalette.surface)
                Section {
                    Text("Also available in Files → On My iPhone → Skiff → Received.")
                    Text("Uninstalling Skiff removes its Outbox and Received folders. Save copies elsewhere first. Originals on the source device or in your Photos/Files library are kept.").font(.caption).foregroundStyle(.secondary)
                }.listRowBackground(MobilePalette.surface)
            }.scrollContentBackground(.hidden).background(MobilePalette.background)
                .navigationTitle("Saved copies").navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom) { if model.busy { transferBar } }
        }
    }

    private func page<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) { content() }.padding(22).frame(maxWidth: 700).frame(maxWidth: .infinity)
            }.background(MobilePalette.background).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom) { if model.busy { transferBar } }
        }
    }
    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) { content() }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .background(MobilePalette.surface, in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(MobilePalette.border, lineWidth: 1) }
    }
    private func eyebrow(_ value: String) -> some View { Text(value).font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(MobilePalette.cyan) }
    private func fileRow(_ name: String, symbol: String, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(MobilePalette.cyan)
            Text(name).lineLimit(2).foregroundStyle(.primary)
            Spacer()
            Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? MobilePalette.cyan : Color.secondary)
        }.frame(minHeight: 44).contentShape(Rectangle())
    }
    private var transferBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text(model.status).font(.callout).textSelection(.enabled); Spacer(); Button("Cancel", role: .destructive) { model.cancel() } }
            if let fraction = model.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
            if let speed = model.speed { Text(String(format: "Current file average: %.1f MB/s", speed)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        }.padding(16).background(MobilePalette.surface)
    }
}
