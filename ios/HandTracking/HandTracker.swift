import AVFoundation
import Vision
import SwiftUI

/// One detected hand: 21 points in normalized image coordinates (origin top-left, 0...1).
struct TrackedHand: Identifiable {
    let id: Int
    let points: [CGPoint?]
    let isLeft: Bool?
}

/// Joint order matches MediaPipe's 21 hand landmarks (wrist, then thumb → little finger, base → tip).
let handJoints: [VNHumanHandPoseObservation.JointName] = [
    .wrist,
    .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
    .indexMCP, .indexPIP, .indexDIP, .indexTip,
    .middleMCP, .middlePIP, .middleDIP, .middleTip,
    .ringMCP, .ringPIP, .ringDIP, .ringTip,
    .littleMCP, .littlePIP, .littleDIP, .littleTip,
]

let handConnections: [(Int, Int)] = [
    (0, 1), (1, 2), (2, 3), (3, 4), (0, 5), (5, 6), (6, 7), (7, 8), (5, 9), (9, 10), (10, 11), (11, 12),
    (9, 13), (13, 14), (14, 15), (15, 16), (13, 17), (0, 17), (17, 18), (18, 19), (19, 20),
]

final class HandTracker: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var hands: [TrackedHand] = []
    @Published var imageSize: CGSize = CGSize(width: 1080, height: 1920)
    @Published var fps: Int = 0
    @Published var usingFront = true
    @Published var errorMessage: String?

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let videoQueue = DispatchQueue(label: "camera.video")
    private let output = AVCaptureVideoDataOutput()
    private let request: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()
    private let streamer = HandStreamer()
    private var streamMode: StreamMode = .osc
    private var streaming = false
    private var frameCount = 0
    /// Smoothed hands from the last frame (wrist position + left/right score), used to keep labels steady.
    private var previous: [(id: Int, wrist: CGPoint, score: Double)] = []
    private var nextID = 0
    private var mirrored = true // front camera frames are mirrored
    private var swapSides = false
    private var fpsStart = CACurrentMediaTime()

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.configure() } else { self.fail("カメラの使用が許可されていません。設定アプリで許可してください。") }
            }
        default:
            fail("カメラの使用が許可されていません。設定アプリで許可してください。")
        }
    }

    func stop() {
        sessionQueue.async { self.session.stopRunning() }
    }

    func flipCamera() {
        DispatchQueue.main.async { self.usingFront.toggle(); self.hands = [] }
        configure()
    }

    /// Sends hand data to a PC over Wi-Fi (OSC / UDP). Pass enabled = false to stop.
    func setStreaming(enabled: Bool, transport: StreamTransport, host: String, port: UInt16, mode: StreamMode) {
        videoQueue.async {
            self.streaming = enabled && (transport == .usb || !host.isEmpty)
            self.streamMode = mode
            self.streamer.update(enabled: self.streaming, transport: transport, host: host, port: port)
        }
    }

    /// Manual override for the left/right label (settings screen).
    func setSwapSides(_ swap: Bool) {
        videoQueue.async { self.swapSides = swap; self.previous = [] }
    }

    private func fail(_ message: String) {
        DispatchQueue.main.async { self.errorMessage = message }
    }

    private func configure() {
        sessionQueue.async {
            let front = DispatchQueue.main.sync { self.usingFront }
            self.session.beginConfiguration()
            self.session.sessionPreset = .hd1280x720
            self.session.inputs.forEach { self.session.removeInput($0) }
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: front ? .front : .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                self.fail("カメラを開けませんでした。")
                return
            }
            self.session.addInput(input)
            if !self.session.outputs.contains(self.output), self.session.canAddOutput(self.output) {
                self.output.alwaysDiscardsLateVideoFrames = true
                self.output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                self.output.setSampleBufferDelegate(self, queue: self.videoQueue)
                self.session.addOutput(self.output)
            }
            // Deliver upright, preview-matching frames so Vision points map straight onto the screen.
            if let connection = self.output.connection(with: .video) {
                if connection.isVideoOrientationSupported { connection.videoOrientation = .portrait }
                if connection.isVideoMirroringSupported { connection.isVideoMirrored = front }
                let isMirrored = connection.isVideoMirroringSupported && front
                self.videoQueue.async { self.mirrored = isMirrored; self.previous = [] }
            }
            self.session.commitConfiguration()
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        var found: [TrackedHand] = []
        var current: [(id: Int, wrist: CGPoint, score: Double)] = []
        var used = Set<Int>()
        do {
            try handler.perform([request])
            for obs in request.results ?? [] {
                let all = try obs.recognizedPoints(.all)
                let pts: [CGPoint?] = handJoints.map { name in
                    guard let p = all[name], p.confidence > 0.3 else { return nil }
                    return CGPoint(x: p.location.x, y: 1 - p.location.y) // Vision is bottom-left origin
                }
                // Vision's chirality does not depend on whether the palm or the back faces the camera,
                // so it is the signal to use. On device it came back swapped (a left hand seen with the
                // unmirrored back camera was reported .right). An image of a left hand looks the same to
                // Vision from the back camera (back of hand) and the mirrored front camera (palm), so the
                // same swap applies to both cameras. `swapSides` lets the user flip it if it is still wrong.
                var vote = 0.0
                if #available(iOS 15.0, *) {
                    switch obs.chirality {
                    case .left: vote = -1
                    case .right: vote = 1
                    default: vote = 0
                    }
                }
                if swapSides { vote = -vote }
                let wrist = pts[0] ?? pts.compactMap { $0 }.first ?? .zero
                // Follow the same hand from frame to frame and average its votes, so one bad frame
                // does not flip the label.
                let match = previous
                    .filter { !used.contains($0.id) }
                    .min { hypot($0.wrist.x - wrist.x, $0.wrist.y - wrist.y) < hypot($1.wrist.x - wrist.x, $1.wrist.y - wrist.y) }
                var id: Int
                var score: Double
                if let m = match, hypot(m.wrist.x - wrist.x, m.wrist.y - wrist.y) < 0.25 {
                    id = m.id
                    score = m.score * 0.8 + vote * 0.2
                } else {
                    id = nextID; nextID += 1
                    score = vote
                }
                used.insert(id)
                current.append((id, wrist, score))
                let left: Bool? = abs(score) < 0.05 ? nil : score > 0
                found.append(TrackedHand(id: id, points: pts, isLeft: left))
            }
        } catch {
            return
        }
        // Two hands can't both be the same side: if they agree, trust the more certain one.
        if found.count == 2, let a = found[0].isLeft, a == found[1].isLeft {
            let i = abs(current[0].score) >= abs(current[1].score) ? 1 : 0
            found[i] = TrackedHand(id: found[i].id, points: found[i].points, isLeft: !a)
        }
        previous = current
        if streaming { streamer.send(hands: found, mode: streamMode) }
        frameCount += 1
        let now = CACurrentMediaTime()
        var newFps: Int? = nil
        if now - fpsStart >= 1 {
            newFps = Int(Double(frameCount) / (now - fpsStart))
            frameCount = 0
            fpsStart = now
        }
        DispatchQueue.main.async {
            self.hands = found
            self.imageSize = size
            if let f = newFps { self.fps = f }
        }
    }
}

