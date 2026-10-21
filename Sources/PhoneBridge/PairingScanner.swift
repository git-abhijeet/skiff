import SwiftUI
import AVFoundation
import Vision

struct PairingScanner: View {
    @Environment(\.dismiss) private var dismiss
    let paired: (String) -> Void
    @State private var message = "Point your Mac camera at the QR displayed on the other device."
    var body: some View {
        VStack(spacing: 16) {
            Text("Scan pairing QR").font(.title2.bold())
            CameraPreview(message: $message, paired: paired).frame(width: 520, height: 340)
            Text(message).font(.callout)
            Button("Cancel") { dismiss() }
        }.padding(24)
    }
}
private struct CameraPreview: NSViewRepresentable {
    @Binding var message: String
    let paired: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(message: $message, paired: paired) }
    func makeNSView(context: Context) -> NSView {
        let view = NSView(); view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: context.coordinator.session)
        layer.videoGravity = .resizeAspectFill; view.layer = layer
        context.coordinator.start(); return view
    }
    func updateNSView(_ view: NSView, context: Context) { view.layer?.frame = view.bounds }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.stop() }
    final class Coordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
        let session = AVCaptureSession()
        let queue = DispatchQueue(label: "PhoneBridge.camera")
        var message: Binding<String>; let paired: (String) -> Void
        private var stopped = false; private var found = false; private var last: Double = 0
        init(message: Binding<String>, paired: @escaping (String) -> Void) { self.message = message; self.paired = paired }
        func start() {
            AVCaptureDevice.requestAccess(for: .video) { allowed in
                self.queue.async {
                    guard !self.stopped else { return }
                    guard allowed, let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), self.session.canAddInput(input) else {
                        DispatchQueue.main.async { self.message.wrappedValue = "Camera unavailable. Allow camera access in System Settings, or paste the pairing link." }; return
                    }
                    self.session.beginConfiguration(); self.session.addInput(input)
                    let output = AVCaptureVideoDataOutput(); output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(self, queue: self.queue)
                    if self.session.canAddOutput(output) { self.session.addOutput(output) }
                    self.session.commitConfiguration(); self.session.startRunning()
                }
            }
        }
        func stop() { queue.async { self.stopped = true; self.session.stopRunning() } }
        func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
            let now = ProcessInfo.processInfo.systemUptime
            guard !found, now - last > 0.25, let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }; last = now
            let request = VNDetectBarcodesRequest(); request.symbologies = [.qr]
            try? VNImageRequestHandler(cvPixelBuffer: image).perform([request])
            guard let link = request.results?.compactMap(\.payloadStringValue).first(where: { (try? WirelessPairing(link: $0)) != nil }) else { return }
            found = true; DispatchQueue.main.async { self.paired(link) }
        }
    }
}
