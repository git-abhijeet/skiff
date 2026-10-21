import Foundation
import SwiftUI

struct PeerRuntime {
    static var java: URL? {
        if let path = ProcessInfo.processInfo.environment["PHONEBRIDGE_PEER_JAVA"] { return URL(fileURLWithPath: path) }
        #if arch(arm64)
        let runtime = "peer-runtime-arm64"
        #else
        let runtime = "peer-runtime-x64"
        #endif
        return Bundle.main.resourceURL?.appendingPathComponent(runtime + "/bin/java")
    }
    static var jar: URL? {
        if let path = ProcessInfo.processInfo.environment["PHONEBRIDGE_PEER_JAR"] { return URL(fileURLWithPath: path) }
        return Bundle.main.resourceURL?.appendingPathComponent("PhoneBridge-Peer.jar")
    }
    static var available: Bool { guard let java, let jar else { return false }; return FileManager.default.isExecutableFile(atPath: java.path) && FileManager.default.fileExists(atPath: jar.path) }
    static func process(_ operation: String) throws -> Process {
        guard available, let java, let jar else { throw BridgeError.message("Computer transfers are unavailable in this build. Install the complete PhoneBridge app.") }
        let child = Process(); child.executableURL = java; child.arguments = ["-jar", jar.path, operation]; return child
    }
}

final class PeerTransferProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var child: Process?
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; let active = child; lock.unlock(); if active?.isRunning == true { active?.terminate() } }
    func run(_ pairing: WirelessPairing, upload: Bool, source: String, parent: String, preflight: Bool = false, output: (@Sendable (String) -> Void)? = nil) throws -> String {
        let process = try PeerRuntime.process(preflight ? "preflight" : "transfer")
        let input = Pipe(), pipe = Pipe(); process.standardInput = input; process.standardOutput = pipe; process.standardError = pipe
        lock.lock(); if cancelled { lock.unlock(); throw BridgeError.message("Transfer cancelled. Retry the same source and destination to resume.") }; child = process; lock.unlock()
        defer { lock.lock(); child = nil; lock.unlock() }
        try process.run()
        lock.lock(); let stopped = cancelled; lock.unlock(); if stopped, process.isRunning { process.terminate() }
        let payload = try JSONSerialization.data(withJSONObject: ["link": pairing.executable, "upload": upload, "source": source, "parent": parent])
        try input.fileHandleForWriting.write(contentsOf: payload); try input.fileHandleForWriting.close()
        var captured = Data()
        while true { let data = pipe.fileHandleForReading.availableData; if data.isEmpty { break }; captured.append(data); output?(String(decoding: data, as: UTF8.self)) }
        process.waitUntilExit()
        lock.lock(); let didCancel = cancelled; lock.unlock()
        if didCancel { throw BridgeError.message("Transfer cancelled. Select the same files and destination to resume safely.") }
        let text = String(decoding: captured, as: UTF8.self)
        guard process.terminationStatus == 0 else { throw BridgeError.message(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return text
    }
}

@MainActor final class ComputerSharingModel: ObservableObject {
    @Published var links: [String] = []
    @Published var message = "Choose the folder this computer will share."
    @Published var folder: URL?
    @Published var allowWrite = true
    @Published var allowDelete = false
    private var child: Process?
    private var input: Pipe?
    var isSharing: Bool { child?.isRunning == true }
    private var cable: CableShareAnnouncer?
    private var attempt = UUID()
    func choose() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let write = allowWrite, delete = allowDelete
        endSharing(); self.folder = folder; message = "Starting secure sharing…"; let generation = attempt
        do {
            let process = try PeerRuntime.process("serve")
            let state = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PhoneBridge/Peer/identity")
            process.arguments! += [folder.path, state.path, write ? "write" : "read", delete ? "delete" : "nodelete"]
            let input = Pipe(), output = Pipe(), error = Pipe(); self.input = input; process.standardInput = input; process.standardOutput = output; process.standardError = error
            child = process
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let links = value["links"] as? [String] else { return }
                DispatchQueue.main.async {
                    guard let self, self.attempt == generation else { return }
                    self.links = links
                    self.cable = CableShareAnnouncer(links: links)
                    self.message = self.cable == nil
                        ? "Sharing only \(folder.lastPathComponent). Copy a pairing link to the other computer, or scan the QR on Android."
                        : "Sharing only \(folder.lastPathComponent). A directly cabled Mac can find this share automatically."
                }
            }
            process.terminationHandler = { [weak self] process in
                let data = error.fileHandleForReading.readDataToEndOfFile()
                DispatchQueue.main.async { guard let self, self.attempt == generation else { return }; self.cable?.stop(); self.cable = nil; self.links = []; self.message = process.terminationStatus == 0 ? "Sharing stopped." : String(decoding: data, as: UTF8.self).prefix(300).description }
            }
            try process.run()
        } catch { message = error.localizedDescription }
    }
    private func endSharing() { attempt = UUID(); cable?.stop(); cable = nil; try? input?.fileHandleForWriting.close(); input = nil; if child?.isRunning == true { child?.terminate() }; child = nil; links = [] }
    func stop() { endSharing(); allowWrite = true; allowDelete = false }
    deinit { if child?.isRunning == true { child?.terminate() } }
}

struct ComputerConnectionView: View {
    @ObservedObject var sharing: ComputerSharingModel
    @StateObject private var cable = CableDiscoveryModel()
    @Environment(\.dismiss) private var dismiss
    let pair: (String) -> Void
    @State private var link = ""
    @State private var selected = 0
    @State private var scanning = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect another device").font(.title.bold())
            Text("Use the same Wi-Fi, a phone hotspot, or a direct cable connection supported by both Macs.").font(.callout)
            Text("Browse another computer or phone").font(.headline)
            ForEach(cable.nearby, id: \.endpoint) { result in
                Button("Connect to \(result.endpoint.cableDisplayName) over cable") {
                    cable.connect(result) { value in dismiss(); pair(value) }
                }.buttonStyle(.borderedProminent)
            }
            Text(cable.message).font(.caption).foregroundStyle(.secondary)
            SecureField("Paste its PhoneBridge pairing link", text: $link).textFieldStyle(.roundedBorder)
            Button("Connect using link") { dismiss(); pair(link) }.disabled(link.isEmpty)
            Button("Scan another device’s QR") { scanning = true }
            Divider()
            Text("Let another device browse this Mac").font(.headline)
            Toggle("Allow uploads and new folders", isOn: $sharing.allowWrite).disabled(!sharing.links.isEmpty)
            Toggle("Allow permanent deletion", isOn: $sharing.allowDelete).disabled(!sharing.links.isEmpty)
            Text("Deletion is off by default. Permissions are enforced by the sharing server and cannot be changed until sharing stops.").font(.caption).foregroundStyle(.secondary)
            Button("Choose folder to share…") { sharing.choose(); selected = 0 }
            Text(sharing.message).font(.callout)
            if !sharing.links.isEmpty {
                Picker("Network address", selection: $selected) { ForEach(Array(sharing.links.enumerated()), id: \.offset) { i, link in Text((try? WirelessPairing(link: link).host) ?? "Network").tag(i) } }
                if selected < sharing.links.count, let image = laptopQRCode(sharing.links[selected]) { HStack { Spacer(); Image(nsImage: image).interpolation(.none).resizable().frame(width: 230, height: 230).padding(8).background(.white); Spacer() } }
                Button("Copy pairing link") { guard selected < sharing.links.count else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(sharing.links[selected], forType: .string) }
            }
            HStack { Button("Stop sharing") { sharing.stop() }.disabled(sharing.links.isEmpty); Spacer(); Button("Done") { dismiss() } }
            Text("Sharing stays on when this panel closes. A directly cabled Mac can connect without a link; anyone holding the pairing link can also access the chosen folder. Stop sharing when finished.").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(width: 570).sheet(isPresented: $scanning) { PairingScanner(paired: { value in scanning = false; link = value }) }
        .onAppear { cable.start() }.onDisappear { cable.stop() }
    }
}
