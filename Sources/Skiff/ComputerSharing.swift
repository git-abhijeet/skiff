import Foundation
import SwiftUI

struct PeerRuntime {
    static var java: URL? {
        if let path = ProcessInfo.processInfo.environment["SKIFF_PEER_JAVA"] { return URL(fileURLWithPath: path) }
        #if arch(arm64)
        let runtime = "peer-runtime-arm64"
        #else
        let runtime = "peer-runtime-x64"
        #endif
        return Bundle.main.resourceURL?.appendingPathComponent(runtime + "/bin/java")
    }
    static var jar: URL? {
        if let path = ProcessInfo.processInfo.environment["SKIFF_PEER_JAR"] { return URL(fileURLWithPath: path) }
        return Bundle.main.resourceURL?.appendingPathComponent("Skiff-Peer.jar")
    }
    static var available: Bool { guard let java, let jar else { return false }; return FileManager.default.isExecutableFile(atPath: java.path) && FileManager.default.fileExists(atPath: jar.path) }
    static func process(_ operation: String) throws -> Process {
        guard available, let java, let jar else { throw BridgeError.message("Computer transfers are unavailable in this build. Install the complete Skiff app.") }
        let child = Process(); child.executableURL = java; child.arguments = ["-jar", jar.path, operation]; return child
    }
}

final class PeerTransferProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var child: Process?
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; let active = child; lock.unlock(); if active?.isRunning == true { active?.terminate() } }
    func run(_ pairing: WirelessPairing, upload: Bool, source: String, parent: String, preflight: Bool = false, output: (@Sendable (String) -> Void)? = nil) throws -> String {
        let payload = try JSONSerialization.data(withJSONObject: ["link": pairing.executable, "upload": upload, "source": source, "parent": parent])
        return try run(operation: preflight ? "preflight" : "transfer", payload: payload, output: output)
    }
    func run(operation: String, payload: Data, output: (@Sendable (String) -> Void)? = nil) throws -> String {
        let process = try PeerRuntime.process(operation)
        let input = Pipe(), pipe = Pipe(); process.standardInput = input; process.standardOutput = pipe; process.standardError = pipe
        lock.lock(); if cancelled { lock.unlock(); throw BridgeError.message("Transfer cancelled. Retry the same source and destination to resume.") }; child = process; lock.unlock()
        defer { lock.lock(); child = nil; lock.unlock() }
        try process.run()
        lock.lock(); let stopped = cancelled; lock.unlock(); if stopped, process.isRunning { process.terminate() }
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

final class PeerEventReader: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    func consume(_ data: Data) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        buffer.append(data)
        guard buffer.count <= 65536 else { buffer.removeAll(); return [] }
        var events: [[String: Any]] = []
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<end])
            buffer.removeSubrange(...end)
            if let value = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { events.append(value) }
        }
        return events
    }
}

enum ComputerCode {
    static func normalize(_ input: String) -> String? {
        let code = input.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        return code.utf8.count == 8 && code.utf8.allSatisfy { (48...57).contains($0) } ? code : nil
    }
}

@MainActor final class ComputerCodeConnector: ObservableObject {
    @Published var busy = false
    @Published var message = "Enter the eight-digit code from the sharing laptop."
    private var runner: PeerTransferProcess?
    private var attempt = UUID()
    func connect(_ input: String, paired: @escaping (String) -> Void) {
        guard !busy, let code = ComputerCode.normalize(input) else { return }
        let runner = PeerTransferProcess(), ticket = UUID()
        self.runner = runner; attempt = ticket; busy = true
        message = "Finding the laptop… approve the connection on its screen when asked."
        Task {
            do {
                let name = String((Host.current().localizedName ?? "Mac").prefix(80))
                let payload = try JSONSerialization.data(withJSONObject: ["code": code, "name": name])
                let output = try await Task.detached { try runner.run(operation: "pair-code", payload: payload) }.value
                guard attempt == ticket else { return }
                guard let value = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any], let link = value["link"] as? String else {
                    throw BridgeError.message("The laptop returned an invalid pairing response. Try a new code.")
                }
                _ = try WirelessPairing(link: link)
                busy = false; self.runner = nil; message = "Pairing approved. Connecting…"
                paired(link)
            } catch {
                guard attempt == ticket else { return }
                busy = false; self.runner = nil; message = error.localizedDescription
            }
        }
    }
    func cancel() { attempt = UUID(); runner?.cancel(); runner = nil; busy = false }
}

struct CodeConnectionRequest: Identifiable {
    let id: String
    let name: String
}

@MainActor final class ComputerSharingModel: ObservableObject {
    @Published var links: [String] = []
    @Published var message = "Choose the folder this computer will share."
    @Published var folder: URL?
    @Published var allowWrite = true
    @Published var allowDelete = false
    @Published var code = ""
    @Published var codeExpires = Date.distantPast
    @Published var pendingConnection: CodeConnectionRequest?
    @Published var codeMessage = ""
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
            let state = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Skiff/Peer/identity")
            process.arguments! += [folder.path, state.path, write ? "write" : "read", delete ? "delete" : "nodelete"]
            let input = Pipe(), output = Pipe(), error = Pipe(); self.input = input; process.standardInput = input; process.standardOutput = output; process.standardError = error
            child = process
            let events = PeerEventReader()
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                for value in events.consume(data) {
                    DispatchQueue.main.async {
                        guard let self, self.attempt == generation else { return }
                        if let links = value["links"] as? [String] {
                            self.links = links; self.cable = CableShareAnnouncer(links: links)
                            self.message = "Sharing only \(folder.lastPathComponent). Enter the code on the other laptop, then approve its connection here."
                        }
                        if let pairing = value["pairing"] as? [String: Any], let code = pairing["code"] as? String, let expiry = pairing["expires"] as? Double {
                            self.code = code; self.codeExpires = Date(timeIntervalSince1970: expiry / 1000)
                            self.codeMessage = "One connection per code. Expires after five minutes."
                        }
                        if let error = value["codeError"] as? String { self.codeMessage = error }
                        if value["event"] as? String == "approval", let request = value["request"] as? String, let name = value["name"] as? String {
                            self.pendingConnection = CodeConnectionRequest(id: request, name: name)
                        }
                        if value["event"] as? String == "approval-ended", let request = value["request"] as? String, self.pendingConnection?.id == request { self.pendingConnection = nil }
                    }
                }
            }
            process.terminationHandler = { [weak self] process in
                let data = error.fileHandleForReading.readDataToEndOfFile()
                DispatchQueue.main.async { guard let self, self.attempt == generation else { return }; self.cable?.stop(); self.cable = nil; self.links = []; self.code = ""; self.pendingConnection = nil; self.message = process.terminationStatus == 0 ? "Sharing stopped." : String(decoding: data, as: UTF8.self).prefix(300).description }
            }
            try process.run()
        } catch { message = error.localizedDescription }
    }
    private func command(_ value: [String: Any]) {
        do {
            guard let input, isSharing else { throw BridgeError.message("Start sharing a folder first.") }
            var data = try JSONSerialization.data(withJSONObject: value); data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch { codeMessage = error.localizedDescription }
    }
    func newCode() { command(["action": "renew"]) }
    func answerConnection(_ accept: Bool) {
        guard let request = pendingConnection else { return }
        pendingConnection = nil
        command(["action": "approval", "request": request.id, "accept": accept])
        if accept { code = ""; codeMessage = "Connection approved. Generate a new code to pair another laptop." }
    }
    private func endSharing() { attempt = UUID(); cable?.stop(); cable = nil; try? input?.fileHandleForWriting.close(); input = nil; if child?.isRunning == true { child?.terminate() }; child = nil; links = []; code = ""; pendingConnection = nil; codeMessage = "" }
    func stop() { endSharing(); allowWrite = true; allowDelete = false }
    deinit { if child?.isRunning == true { child?.terminate() } }
}

struct CodeApprovalAlert: ViewModifier {
    @ObservedObject var sharing: ComputerSharingModel
    var enabled = true
    func body(content: Content) -> some View {
        content.alert("Allow this computer to connect?", isPresented: Binding(get: { enabled && sharing.pendingConnection != nil }, set: { _ in }), presenting: sharing.pendingConnection) { _ in
            Button("Decline", role: .cancel) { sharing.answerConnection(false) }
            Button("Allow connection") { sharing.answerConnection(true) }
        } message: { request in
            Text("\(request.name) entered your pairing code. Allow access to the folder you chose to share, with this session’s selected permissions?")
        }
    }
}

struct ComputerConnectionView: View {
    @ObservedObject var sharing: ComputerSharingModel
    @StateObject private var cable = CableDiscoveryModel()
    @Environment(\.dismiss) private var dismiss
    let pair: (String) -> Void
    @State private var link = ""
    @State private var selected = 0
    @State private var scanning = false
    @State private var code = ""
    @StateObject private var connector = ComputerCodeConnector()
    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect another device").font(.title.bold())
            Text("Use the same Wi-Fi, a phone hotspot, or a direct cable connection supported by both Macs.").font(.callout)
            Text("Browse another computer or phone").font(.headline)
            TextField("Eight-digit pairing code", text: $code).textFieldStyle(.roundedBorder).privacySensitive().disabled(connector.busy)
            HStack {
                Button("Connect using code") { connector.connect(code) { value in dismiss(); pair(value) } }
                    .buttonStyle(.borderedProminent).disabled(ComputerCode.normalize(code) == nil || connector.busy)
                if connector.busy { ProgressView().controlSize(.small); Button("Cancel") { connector.cancel() } }
            }
            Text(connector.message).font(.caption).textSelection(.enabled)
            ForEach(cable.nearby, id: \.endpoint) { result in
                Button("Connect to \(result.endpoint.cableDisplayName) over cable") {
                    cable.connect(result) { value in dismiss(); pair(value) }
                }.buttonStyle(.borderedProminent)
            }
            Text(cable.message).font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Phone QR / advanced pairing link") {
                SecureField("Paste its Skiff pairing link", text: $link).textFieldStyle(.roundedBorder)
                Button("Connect using link") { dismiss(); pair(link) }.disabled(link.isEmpty || connector.busy)
                Button("Scan another device’s QR") { scanning = true }.disabled(connector.busy)
            }
            Divider()
            Text("Let another device browse this Mac").font(.headline)
            Toggle("Allow uploads and new folders", isOn: $sharing.allowWrite).disabled(!sharing.links.isEmpty)
            Toggle("Allow permanent deletion", isOn: $sharing.allowDelete).disabled(!sharing.links.isEmpty)
            Text("Deletion is off by default. Permissions are enforced by the sharing server and cannot be changed until sharing stops.").font(.caption).foregroundStyle(.secondary)
            Button("Choose folder to share…") { sharing.choose(); selected = 0 }
            Text(sharing.message).font(.callout)
            if !sharing.links.isEmpty {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if !sharing.code.isEmpty, context.date < sharing.codeExpires {
                        Text(sharing.code).font(.system(size: 36, weight: .bold, design: .monospaced)).textSelection(.enabled).privacySensitive().accessibilityLabel("Pairing code \(sharing.code)")
                        Text("Expires in \(max(0, Int(sharing.codeExpires.timeIntervalSince(context.date)))) seconds").font(.caption)
                    } else { Text("Generate a new code to connect another laptop.").font(.caption) }
                }
                Text(sharing.codeMessage).font(.caption)
                Button("New pairing code") { sharing.newCode() }
                DisclosureGroup("Show QR for a phone / pairing link") {
                Picker("Network address", selection: $selected) { ForEach(Array(sharing.links.enumerated()), id: \.offset) { i, link in Text((try? WirelessPairing(link: link).host) ?? "Network").tag(i) } }
                if selected < sharing.links.count, let image = laptopQRCode(sharing.links[selected]) { HStack { Spacer(); Image(nsImage: image).interpolation(.none).resizable().frame(width: 230, height: 230).padding(8).background(.white); Spacer() } }
                Button("Copy pairing link") { guard selected < sharing.links.count else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(sharing.links[selected], forType: .string) }
                }
            }
            HStack { Button("Stop sharing") { sharing.stop() }.disabled(sharing.links.isEmpty); Spacer(); Button("Done") { dismiss() } }
            Text("Sharing stays on when this panel closes. A directly cabled Mac can connect without a link; anyone holding the pairing link can also access the chosen folder. Stop sharing when finished.").font(.caption).foregroundStyle(.secondary)
        }.padding(24)
        }.background(SkiffPalette.background).preferredColorScheme(.dark).tint(SkiffPalette.blue)
        .frame(width: 600, height: 680).sheet(isPresented: $scanning) { PairingScanner(paired: { value in scanning = false; link = value }) }
        .modifier(CodeApprovalAlert(sharing: sharing))
        .onAppear { cable.start() }.onDisappear { cable.stop(); connector.cancel() }
    }
}
