import AVFoundation
import CoreVideo
import Foundation

public enum CameraError: Error, CustomStringConvertible {
    case noDevice, notAuthorized, cannotAddInput, cannotAddOutput
    public var description: String {
        switch self {
        case .noDevice: return "No camera found."
        case .notAuthorized: return "Camera access was denied. Allow it in System Settings > Privacy & Security > Camera."
        case .cannotAddInput: return "Could not open the camera."
        case .cannotAddOutput: return "Could not read frames from the camera."
        }
    }
}

/// Minimal frame grabber. Delivers CVPixelBuffers on a private queue.
public final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// Exposed so a UI can attach an AVCaptureVideoPreviewLayer.
    public let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "macfaceunlock.camera")
    private var handler: ((CVPixelBuffer) -> Void)?

    public override init() { super.init() }

    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    public func start(onFrame: @escaping (CVPixelBuffer) -> Void) throws {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { throw CameraError.notAuthorized }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external],
            mediaType: .video, position: .unspecified)
        guard let device = discovery.devices.first ?? AVCaptureDevice.default(for: .video) else { throw CameraError.noDevice }
        let input = try AVCaptureDeviceInput(device: device)

        session.beginConfiguration()
        session.sessionPreset = .vga640x480
        guard session.canAddInput(input) else { throw CameraError.cannotAddInput }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw CameraError.cannotAddOutput }
        session.addOutput(output)
        session.commitConfiguration()

        handler = onFrame
        session.startRunning()
    }

    public func stop() {
        session.stopRunning()
        handler = nil
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        handler?(pixelBuffer)
    }
}
