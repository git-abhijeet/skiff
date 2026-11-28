import Foundation
import Darwin

func stopTestProcess(_ process: Process, input: Pipe? = nil) {
    try? input?.fileHandleForWriting.close()
    waitForTestProcess(process, seconds: 2)
    if process.isRunning {
        process.terminate()
        waitForTestProcess(process, seconds: 2)
    }
    if process.isRunning {
        Darwin.kill(process.processIdentifier, SIGKILL)
        waitForTestProcess(process, seconds: 2)
    }
}

private func waitForTestProcess(_ process: Process, seconds: TimeInterval) {
    let deadline = Date().addingTimeInterval(seconds)
    while process.isRunning && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.01)
    }
}
