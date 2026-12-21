import AVFoundation
import SwiftUI

/// Live, mirrored camera preview.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        return v
    }
    func updateNSView(_ nsView: PreviewView, context: Context) {}

    final class PreviewView: NSView {
        let previewLayer = AVCaptureVideoPreviewLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            previewLayer.videoGravity = .resizeAspectFill
            layer = previewLayer
            if let c = previewLayer.connection, c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = true
            }
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            // The connection exists only once the session is attached.
            if let c = previewLayer.connection, c.isVideoMirroringSupported, !c.isVideoMirrored {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = true
            }
        }
    }
}

/// Face ID–style ring of ticks around the camera circle.
struct ScanRing: View {
    let segments: [Bool]
    var complete: Bool = false

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                ForEach(segments.indices, id: \.self) { i in
                    Capsule()
                        .fill(segments[i] ? Color.green : Color.secondary.opacity(0.25))
                        .frame(width: 3, height: segments[i] ? size * 0.075 : size * 0.05)
                        .offset(y: -size / 2 + size * 0.04)
                        .rotationEffect(.degrees(Double(i) / Double(segments.count) * 360 + 90))
                        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: segments[i])
                }
            }
            .frame(width: size, height: size)
            .scaleEffect(complete ? 1.04 : 1)
            .animation(.spring(response: 0.4, dampingFraction: 0.5), value: complete)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Camera circle + ring, used by both sheets.
struct ScannerView: View {
    @ObservedObject var capture: CaptureController

    var body: some View {
        ZStack {
            ScanRing(segments: capture.segments, complete: capture.finished)
                .frame(width: 280, height: 280)
            CameraPreview(session: capture.session)
                .frame(width: 210, height: 210)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.quaternary, lineWidth: 1))
                .opacity(capture.finished ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.3), value: capture.finished)
            if capture.finished {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 72, weight: .medium))
                    .foregroundStyle(.white, .green)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.6), value: capture.finished)
    }
}

/// Rounded-square icon in the style of System Settings panes.
struct SettingsIcon: View {
    var systemName: String = ""
    /// Shows the Face Unlock glyph instead of an SF Symbol.
    var glyph: Bool = false
    var color: Color = .green
    var size: CGFloat = 20

    var body: some View {
        Group {
            if glyph {
                FaceGlyph(ticks: size < 32 ? 16 : 28, lineScale: size < 32 ? 1.3 : 1)
                    .frame(width: size * 0.72, height: size * 0.72)
            } else {
                Image(systemName: systemName)
                    .font(.system(size: size * 0.6, weight: .semibold))
            }
        }
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .fill(color.gradient)
            )
    }
}
