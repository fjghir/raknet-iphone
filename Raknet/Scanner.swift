import AVFoundation
import SwiftUI

/// Kamerabild, das laufend QR-Codes liest.
struct Scanner: UIViewRepresentable {
    let onCode: (String) -> Void

    func makeUIView(context: Context) -> CameraView {
        let v = CameraView()
        v.onCode = onCode
        v.start()
        return v
    }
    func updateUIView(_ v: CameraView, context: Context) { v.onCode = onCode }
    static func dismantleUIView(_ v: CameraView, coordinator: ()) { v.stop() }
}

final class CameraView: UIView {
    var onCode: ((String) -> Void)? {
        get { camera.onCode }
        set { camera.onCode = newValue }
    }
    private let camera = Camera()

    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    func start() {
        if let preview = layer as? AVCaptureVideoPreviewLayer {
            preview.session = camera.session
            preview.videoGravity = .resizeAspectFill
        }
        camera.start()
    }

    func stop() { camera.stop() }
}

/// Kamera-Sitzung, läuft auf einer eigenen Warteschlange. Codes kommen auf dem Haupt-Thread an.
final class Camera: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    var onCode: ((String) -> Void)?
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "raknet.kamera")

    func start() { queue.async { self.setup() } }
    func stop() { queue.async { self.session.stopRunning() } }

    private func setup() {
        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) else { return }
        session.beginConfiguration()
        session.addInput(input)
        if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
        let out = AVCaptureMetadataOutput()
        if session.canAddOutput(out) {
            session.addOutput(out)
            out.setMetadataObjectsDelegate(self, queue: .main)
            if out.availableMetadataObjectTypes.contains(.qr) { out.metadataObjectTypes = [.qr] }
        }
        session.commitConfiguration()
        // Das Display ist nur 1,8" groß: Zoom, damit man nicht zu nah ran muss (Schärfe).
        if (try? cam.lockForConfiguration()) != nil {
            cam.videoZoomFactor = min(2.5, cam.activeFormat.videoMaxZoomFactor)
            if cam.isFocusModeSupported(.continuousAutoFocus) { cam.focusMode = .continuousAutoFocus }
            if cam.isExposureModeSupported(.continuousAutoExposure) { cam.exposureMode = .continuousAutoExposure }
            cam.unlockForConfiguration()
        }
        session.startRunning()
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        for case let o as AVMetadataMachineReadableCodeObject in objects {
            if let s = o.stringValue { onCode?(s) }
        }
    }
}
