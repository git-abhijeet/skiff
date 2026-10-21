import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct MobileView: View {
    @StateObject private var model = MobileModel()
    @State private var scanning = false
    @State private var importing = false
    @State private var photos: [PhotosPickerItem] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let info = model.info {
                        Label("Connected to \(info.name)", systemImage: "lock.shield")
                        Button("Disconnect") { model.disconnect() }.disabled(model.busy)
                    } else {
                        Text("On Android, open PhoneBridge → Share this phone. Keep both phones on the same Wi-Fi and both apps open.")
                        TextField("Paste Android pairing link", text: $model.link)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                        HStack {
                            Button { scanning = true } label: { Label("Scan Android QR", systemImage: "qrcode.viewfinder") }
                            Spacer()
                            Button("Connect") { model.connect() }.disabled(model.link.isEmpty)
                        }.disabled(model.busy)
                    }
                } header: { Text("Pair privately") }

                if let info = model.info {
                    Section {
                        Picker("Android storage", selection: Binding(get: { model.storage }, set: { model.browse($0, root: $0) })) {
                            ForEach(info.storages, id: \.path) { Text($0.name).tag($0.path) }
                        }
                        Text(model.path).font(.caption).textSelection(.enabled)
                        HStack {
                            Button { model.browse((model.path as NSString).deletingLastPathComponent) } label: { Label("Up", systemImage: "arrow.up") }
                                .disabled(model.path == model.storage)
                            Spacer()
                            Button { model.browse(model.path) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        }
                        ForEach(model.entries) { entry in
                            Button {
                                if entry.directory { model.browse(entry.path) }
                                else if model.selection.contains(entry.path) { model.selection.remove(entry.path) }
                                else { model.selection.insert(entry.path) }
                            } label: {
                                HStack {
                                    Image(systemName: entry.directory ? "folder.fill" : "doc")
                                    Text(entry.name).foregroundStyle(.primary)
                                    Spacer()
                                    if model.selection.contains(entry.path) { Image(systemName: "checkmark.circle.fill") }
                                    else if entry.directory { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                                }
                            }
                            .accessibilityValue(model.selection.contains(entry.path) ? "Selected" : entry.directory ? "Folder" : "Not selected")
                        }
                        Button { model.receiveSelected() } label: { Label("Receive selected files", systemImage: "arrow.down.circle") }
                            .disabled(model.selection.isEmpty)
                    } header: { Text("Browse Android") }
                    footer: { Text("Tap folders to open them, or select individual files to receive. Existing destination names are never overwritten.") }
                    .disabled(model.busy)
                }

                Section {
                    Button { importing = true } label: { Label("Import from Files", systemImage: "folder") }
                    PhotosPicker(selection: $photos, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                        Label("Import photos and videos", systemImage: "photo.on.rectangle")
                    }
                    ForEach(model.imports, id: \.self) { file in
                        Button {
                            if model.selectedImports.contains(file) { model.selectedImports.remove(file) }
                            else { model.selectedImports.insert(file) }
                        } label: {
                            HStack {
                                Text(file.lastPathComponent).foregroundStyle(.primary)
                                Spacer()
                                if model.selectedImports.contains(file) { Image(systemName: "checkmark.circle.fill") }
                            }
                        }.accessibilityValue(model.selectedImports.contains(file) ? "Selected" : "Not selected")
                    }
                    Button { model.sendSelected() } label: { Label("Send selected files", systemImage: "arrow.up.circle") }
                        .disabled(model.info?.allowsUploads != true || model.selectedImports.isEmpty)
                } header: { Text("Send from iPhone") }
                footer: { Text(model.info?.allowsUploads == false ? "Uploads are disabled by Android. Enable Allow uploads in its sharing screen and pair again." : "Selected files are copied into this app's Outbox, then sent to the Android folder shown above. Originals are never removed. Photos in iCloud may need downloading first.") }
                .disabled(model.busy)

                Section {
                    NavigationLink("Received files (\(model.received.count))") {
                        List(model.received, id: \.self) { file in
                            ShareLink(item: file) { Label(file.lastPathComponent, systemImage: "square.and.arrow.up") }
                        }.navigationTitle("Received files")
                    }
                    Text("Also available in Files → On My iPhone → Ferry → Received. Use Share to save or open a received file elsewhere.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Uninstalling this iPhone app removes its Outbox and Received folders. Save copies elsewhere first. The originals on Android or in your Photos/Files library are kept.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text(model.status).textSelection(.enabled)
                    if model.busy {
                        if let fraction = model.fraction { ProgressView(value: fraction) }
                        else { ProgressView() }
                        if let speed = model.speed { Text(String(format: "Current file average: %.1f MB/s", speed)).font(.caption) }
                        Button("Cancel", role: .destructive) { model.cancel() }
                    }
                    Text("Development build. Stay in the app while copying. Not a full phone migration or an AirDrop implementation.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Transfer status") }
            }
            .navigationTitle("Ferry")
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                QRScanner { value in scanning = false; model.connect(value) }
                    .navigationTitle("Scan Android QR")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { scanning = false } } }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files): model.importFiles(files)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .onChange(of: photos) { items in
            if !items.isEmpty { model.importPhotos(items); photos = [] }
        }
        .onOpenURL { model.connect($0.absoluteString) }
        .onChange(of: scenePhase) { phase in if phase == .background && model.busy { model.cancel() } }
        .alert("Action needs attention", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}
