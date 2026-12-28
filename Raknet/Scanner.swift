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

final class CameraView: UIView, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "raknet.kamera")

    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    func start() {
        let preview = layer as! AVCaptureVideoPreviewLayer
        preview.session = session
        preview.videoGravity = .resizeAspectFill
        queue.async { [self] in
            guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) else { return }
            session.beginConfiguration()
            session.sessionPreset = .hd1920x1080
            session.addInput(input)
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
    }

    func stop() { queue.async { [session] in session.stopRunning() } }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        for case let o as AVMetadataMachineReadableCodeObject in objects {
            if let s = o.stringValue { onCode?(s) }
        }
    }
}
