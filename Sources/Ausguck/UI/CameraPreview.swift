import AVFoundation
import SwiftUI

/// The live picture, drawn by AVFoundation straight from the capture session.
/// Frames go from the camera to the screen in memory; nothing touches a disk.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.attach(session)
        return view
    }

    func updateNSView(_ view: PreviewView, context: Context) {}

    final class PreviewView: NSView {
        private let preview = AVCaptureVideoPreviewLayer()

        func attach(_ session: AVCaptureSession) {
            wantsLayer = true
            preview.session = session
            preview.videoGravity = .resizeAspect
            preview.backgroundColor = .black
            // A lookout shows the room as it is, not as a mirror.
            if let connection = preview.connection, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            layer = preview
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel("Live-Bild der Kamera")
        }
    }
}
