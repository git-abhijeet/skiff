import Foundation
import Security
import CryptoKit

final class PeerTransport: @unchecked Sendable {
    private let session: URLSession

    init(pin: String) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 3600
        configuration.allowsCellularAccess = false
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: PinDelegate(pin: pin), delegateQueue: queue)
    }

    func close() { session.invalidateAndCancel() }

    func request(_ request: URLRequest, download: URL? = nil, expectedBytes: Int64? = nil,
                 upload: URL? = nil, progress: @escaping @Sendable (Int64) -> Void = { _ in }) async throws -> Data {
        let operation = RequestOperation(download: download, expectedBytes: expectedBytes, progress: progress)
        return try await operation.run(session: session, request: request, upload: upload)
    }

    deinit { session.invalidateAndCancel() }
}

private final class PinDelegate: NSObject, URLSessionDelegate {
    let pin: String
    init(pin: String) { self.pin = pin }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let certificate = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let actual = SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
        guard actual == pin else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

private final class RequestOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var continuation: CheckedContinuation<Data, Error>?
    private var cancelled = false
    private let download: URL?
    private let expectedBytes: Int64?
    private let progress: @Sendable (Int64) -> Void
    private var writer: FileHandle?
    private var response: HTTPURLResponse?
    private var data = Data()
    private var received: Int64 = 0
    private var failure: Error?
    private var lastProgressTime: TimeInterval = 0

    init(download: URL?, expectedBytes: Int64?, progress: @escaping @Sendable (Int64) -> Void) {
        self.download = download; self.expectedBytes = expectedBytes; self.progress = progress
    }

    func run(session: URLSession, request: URLRequest, upload: URL?) async throws -> Data {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lock.lock(); self.continuation = continuation; let stopped = cancelled; lock.unlock()
                if stopped { finish(CancellationError()); return }
                do {
                    if let download {
                        writer = try FileHandle(forWritingTo: download)
                        try writer?.seekToEnd()
                    }
                } catch { finish(error); return }
                let task: URLSessionTask = upload.map { session.uploadTask(with: request, fromFile: $0) } ?? session.dataTask(with: request)
                task.delegate = self
                lock.lock(); self.task = task; let shouldCancel = cancelled; lock.unlock()
                task.resume()
                if shouldCancel { task.cancel() }
            }
        } onCancel: { self.cancel() }
    }

    private func cancel() {
        lock.lock(); cancelled = true; let active = task; lock.unlock()
        active?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response as? HTTPURLResponse
        if self.response?.statusCode == 200, let expectedBytes,
           response.expectedContentLength != expectedBytes {
            failure = PeerError.interrupted
            completionHandler(.cancel)
        } else if download == nil && response.expectedContentLength > 16 * 1024 * 1024 {
            failure = PeerError.rejected("The device metadata response is too large.")
            completionHandler(.cancel)
        } else { completionHandler(.allow) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive bytes: Data) {
        do {
            if response?.statusCode == 200, let writer {
                received += Int64(bytes.count)
                guard let expectedBytes, received <= expectedBytes else { throw PeerError.interrupted }
                try writer.write(contentsOf: bytes)
                report(received, total: expectedBytes)
            } else {
                let limit = response?.statusCode == 200 ? 16 * 1024 * 1024 : 4096
                guard data.count + bytes.count <= limit else { throw PeerError.rejected("The device response is too large.") }
                data.append(bytes)
            }
        } catch { failure = error; dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        report(totalBytesSent, total: totalBytesExpectedToSend)
    }

    private func report(_ bytes: Int64, total: Int64?) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastProgressTime >= 0.1 || bytes == total else { return }
        lastProgressTime = now
        progress(bytes)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(failure ?? error)
    }

    private func finish(_ error: Error?) {
        var resultError = error
        if let writer {
            do { try writer.synchronize(); try writer.close() }
            catch { if resultError == nil { resultError = error }; try? writer.close() }
            self.writer = nil
        }
        lock.lock()
        if cancelled { resultError = CancellationError() }
        let continuation = self.continuation
        self.continuation = nil; task = nil
        lock.unlock()
        guard let continuation else { return }
        if let resultError { continuation.resume(throwing: resultError); return }
        guard response?.statusCode == 200 else {
            let detail = String(data: data, encoding: .utf8) ?? "Request rejected by the paired device."
            continuation.resume(throwing: PeerError.rejected(String(detail.prefix(500))))
            return
        }
        if let expectedBytes, received != expectedBytes {
            continuation.resume(throwing: PeerError.interrupted)
        } else { continuation.resume(returning: data) }
    }
}
