import SwiftUI
import AVFoundation

struct QRScanner: UIViewControllerRepresentable {
    let scanned: (String) -> Void
    func makeUIViewController(context: Context) -> CameraController { CameraController(scanned: scanned) }
    func updateUIViewController(_ controller: CameraController, context: Context) {}
    static func dismantleUIViewController(_ controller: CameraController, coordinator: ()) { controller.engine.stop() }
}

final class CameraController: UIViewController {
    let engine = CameraEngine()
    private let scanned: (String) -> Void
    private let message = UILabel()
    private var preview: AVCaptureVideoPreviewLayer?

    init(scanned: @escaping (String) -> Void) { self.scanned = scanned; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        message.numberOfLines = 0; message.textAlignment = .center
        message.text = "Point the camera at the sharing QR on your other device. You can also cancel and use its private pairing link."
        message.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(message)
        NSLayoutConstraint.activate([
            message.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            message.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            message.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24)
        ])
        let completed: @Sendable (Result<String, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            DispatchQueue.main.async {
                switch result {
                case .success(let code): self.scanned(code)
                case .failure(let error): self.message.text = error.localizedDescription
                }
            }
        }
        Task { [self] in
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                message.text = "Camera permission was not granted. Cancel and use a private pairing link, or enable camera access in Settings."
                return
            }
            let preview = AVCaptureVideoPreviewLayer(session: engine.session)
            preview.videoGravity = .resizeAspectFill
            view.layer.insertSublayer(preview, at: 0)
            self.preview = preview
            view.setNeedsLayout()
            engine.start(completed)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: max(0, view.bounds.height - 140))
    }
}

final class CameraEngine: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Skiff.camera")
    private var stopped = false
    private var delivered = false
    private var callback: (@Sendable (Result<String, Error>) -> Void)?

    func start(_ callback: @escaping @Sendable (Result<String, Error>) -> Void) {
        queue.async {
            guard !self.stopped else { return }
            self.callback = callback
            do {
                guard let device = AVCaptureDevice.default(for: .video) else { throw CameraError.unavailable }
                let input = try AVCaptureDeviceInput(device: device)
                let output = AVCaptureMetadataOutput()
                self.session.beginConfiguration()
                guard self.session.canAddInput(input), self.session.canAddOutput(output) else {
                    self.session.commitConfiguration(); throw CameraError.unavailable
                }
                self.session.addInput(input); self.session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: self.queue)
                guard output.availableMetadataObjectTypes.contains(.qr) else {
                    self.session.commitConfiguration(); throw CameraError.unavailable
                }
                output.metadataObjectTypes = [.qr]
                self.session.commitConfiguration()
                self.session.startRunning()
            } catch { callback(.failure(error)) }
        }
    }

    func stop() { queue.async { self.stopped = true; self.session.stopRunning(); self.callback = nil } }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !stopped, !delivered, let code = objects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
        delivered = true
        session.stopRunning()
        callback?(.success(code))
    }

    private enum CameraError: LocalizedError {
        case unavailable
        var errorDescription: String? { "QR scanning is unavailable on this device. Cancel and paste the pairing link instead." }
    }
}
