import Foundation
import Darwin

final class CommandRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var wirelessClient: WirelessClient?
    private var wasCancelled = false
    private var pendingCancel = false

    func cancel() {
        lock.lock()
        wasCancelled = true
        pendingCancel = true
        let active = process
        let network = wirelessClient
        lock.unlock()
        network?.cancel()
        if let active, active.isRunning { active.terminate() }
    }

    func resetCancellation() {
        lock.lock(); wasCancelled = false; pendingCancel = false; lock.unlock()
    }

    func run(_ executable: String, _ args: [String], output: (@Sendable (String) -> Void)? = nil) throws -> String {
        lock.lock()
        if pendingCancel { lock.unlock(); throw BridgeError.message("Transfer cancelled. Partial files may remain.") }
        lock.unlock()
        if executable.hasPrefix("phonebridge://") {
            let client = WirelessClient(try WirelessPairing(link: executable))
            lock.lock(); wirelessClient = client; let cancelled = pendingCancel; lock.unlock()
            defer { client.close(); lock.lock(); wirelessClient = nil; lock.unlock() }
            if cancelled { client.cancel() }
            return try client.run(args, output: output)
        }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        if output != nil {
            env["TERM"] = "xterm-256color"
            env["COLUMNS"] = "160"
        }
        child.environment = env
        var master: Int32 = -1
        var slave: Int32 = -1
        let pipe = Pipe()
        var terminalOutput: FileHandle?
        if output != nil {
            var size = winsize(ws_row: 24, ws_col: 160, ws_xpixel: 0, ws_ypixel: 0)
            guard openpty(&master, &slave, nil, nil, &size) == 0 else {
                throw BridgeError.message("Could not start transfer progress monitoring.")
            }
            terminalOutput = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
            child.standardOutput = terminalOutput
            child.standardError = terminalOutput
        } else {
            child.standardOutput = pipe
            child.standardError = pipe
        }
        defer {
            if master >= 0 { Darwin.close(master) }
            if slave >= 0 { Darwin.close(slave) }
        }
        try child.run()
        if slave >= 0 { Darwin.close(slave); slave = -1 }
        lock.lock(); process = child; let cancelled = pendingCancel; lock.unlock()
        if cancelled { child.terminate() }
        var captured = Data()
        while true {
            let data: Data
            if master >= 0 {
                var bytes = [UInt8](repeating: 0, count: 16384)
                let count = Darwin.read(master, &bytes, bytes.count)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { break }
                data = Data(bytes.prefix(count))
            } else {
                data = pipe.fileHandleForReading.availableData
            }
            if data.isEmpty { break }
            captured.append(data)
            output?(String(decoding: data, as: UTF8.self))
        }
        child.waitUntilExit()
        lock.lock(); process = nil; let didCancel = wasCancelled; lock.unlock()
        let text = String(decoding: captured, as: UTF8.self)
        if didCancel { throw BridgeError.message("Transfer cancelled. Partial files may remain; check them before retrying.") }
        if child.terminationStatus != 0 {
            throw BridgeError.message(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "ADB command failed (\(child.terminationStatus))."
                : text)
        }
        return text
    }
}
