import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Captures a Mac camera and leaves each frame in a shared file that the injected library reads.
/// Format: a header of 4 UInt32 (magic "SMCR", width, height, counter) followed by BGRA without padding.
// `@unchecked Sendable`: the compiler cannot see it, but every field has one owner. `wanted` is only touched on the
// main thread; `session`, `map`, `mapSize` and `sequence` only on `queue` (the capture delegate runs there too).
final class CameraFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let path = "/tmp/simulacro-camera.bin"
    private let queue = DispatchQueue(label: "simulacro.camera")
    private var session: AVCaptureSession?
    private var map: UnsafeMutableRawPointer?
    private var mapSize = 0
    private var sequence: UInt32 = 0
    /// The camera asked for last (main thread): a session that finishes opening after another choice is discarded.
    private var wanted = ""

    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
            mediaType: .video, position: .unspecified
        ).devices
    }

    /// An empty `deviceID` turns the camera off (the app will see the test image). Reports the error, if any, on the main thread.
    func start(deviceID: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        stop()
        wanted = deviceID
        guard !deviceID.isEmpty else { return }
        AVCaptureDevice.requestAccess(for: .video) { granted in
            var message: String?
            if !granted {
                message = L("camera.simulacro_doesnt_have_camera_access")
            } else if let device = AVCaptureDevice(uniqueID: deviceID), let input = try? AVCaptureDeviceInput(device: device) {
                let session = AVCaptureSession()
                if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
                let output = AVCaptureVideoDataOutput()
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                output.alwaysDiscardsLateVideoFrames = true
                output.setSampleBufferDelegate(self, queue: self.queue)
                if session.canAddInput(input), session.canAddOutput(output) {
                    session.addInput(input)
                    session.addOutput(output)
                    session.startRunning()
                    // Opening takes a moment: if the user chose something else meanwhile, this one must not stay on.
                    let current = Thread.isMainThread ? self.wanted == deviceID : DispatchQueue.main.sync { self.wanted == deviceID }
                    if current { self.queue.sync { self.session = session } } else { session.stopRunning() }
                } else {
                    message = L("camera.couldnt_open_that_camera")
                }
            } else {
                message = L("camera.couldnt_open_that_camera")
            }
            let outcome = message
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    func stop() {
        queue.sync {
            session?.stopRunning()
            session = nil
            if let map { munmap(map, mapSize) }
            map = nil
            unlink(Self.path)  // without the file, the library falls back to the test image
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // A frame still queued when the camera was turned off must not bring the file back: the app would see a
        // frozen picture. Same queue as `stop`, so this is ordered with it.
        guard session != nil, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let size = 16 + width * height * 4
        guard let source = CVPixelBufferGetBaseAddress(buffer) else { return }
        if map == nil || mapSize != size {
            if let map { munmap(map, mapSize) }
            map = nil
            // A new file, never a truncated one: the library may still have the old size mapped, and reading past
            // the end of a file shrunk in place kills the app (SIGBUS). The old mapping stays valid after unlink.
            unlink(Self.path)
            // The frames are the Mac's camera: for this user only, and never written through somebody else's link.
            let file = open(Self.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard file >= 0 else { return }
            defer { close(file) }
            guard ftruncate(file, off_t(size)) == 0,
                let address = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0), address != MAP_FAILED
            else { return }
            map = address
            mapSize = size
        }
        guard let map else { return }
        for row in 0..<height {
            memcpy(map + 16 + row * width * 4, source + row * rowBytes, width * 4)
        }
        sequence &+= 1
        let header = map.bindMemory(to: UInt32.self, capacity: 4)
        header[1] = UInt32(width)
        header[2] = UInt32(height)
        header[3] = sequence
        header[0] = 0x5243_4D53  // "SMCR"; written last, once the frame is complete
    }
}
