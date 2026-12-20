import AVFoundation
import MediaPipeTasksVision
import SwiftUI

/// One detected hand: 21 points in normalized image coordinates (origin top-left, 0...1).
struct TrackedHand: Identifiable {
    let id: Int
    let points: [CGPoint?]
    let isLeft: Bool?
}

/// Point order is MediaPipe's 21 hand landmarks (wrist, then thumb → little finger, base → tip).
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
    /// The same MediaPipe hand model the browser version uses. Its left/right answer is much more
    /// reliable than Apple Vision's, whichever side of the hand faces the camera.
    private let landmarker: HandLandmarker? = {
        guard let path = Bundle.main.path(forResource: "hand_landmarker", ofType: "task") else { return nil }
        var o = HandLandmarkerOptions()
        o.baseOptions.modelAssetPath = path
        o.runningMode = .video
        o.numHands = 2
        o.minHandDetectionConfidence = 0.5
        o.minHandPresenceConfidence = 0.5
        o.minTrackingConfidence = 0.5
        return try? HandLandmarker(options: o)
    }()
    private var lastTimestamp = 0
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
                self.output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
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
        guard let landmarker, let image = try? MPImage(pixelBuffer: pixelBuffer) else { return }
        var found: [TrackedHand] = []
        var current: [(id: Int, wrist: CGPoint, score: Double)] = []
        var used = Set<Int>()
        // MediaPipe wants strictly increasing timestamps in milliseconds.
        let ts = max(Int(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) * 1000), lastTimestamp + 1)
        lastTimestamp = ts
        guard let result = try? landmarker.detect(videoFrame: image, timestampInMilliseconds: ts) else { return }
        for (i, marks) in result.landmarks.enumerated() {
            let pts: [CGPoint?] = marks.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            // MediaPipe names the person's own hand for an unmirrored picture (back camera) and the
            // opposite hand for a mirrored one (front camera frames are mirrored here), so swap then.
            var vote = 0.0
            if let cat = result.handedness[safe: i]?.first {
                let isLeftRaw = cat.categoryName == "Left"
                vote = (isLeftRaw != mirrored) ? Double(cat.score) : -Double(cat.score)
            }
            if swapSides { vote = -vote }
            let wrist = pts[0] ?? .zero
            // Follow the same hand from frame to frame and average its votes, so one bad frame
            // does not flip the label.
            let match = previous
                .filter { !used.contains($0.id) }
                .min { hypot($0.wrist.x - wrist.x, $0.wrist.y - wrist.y) < hypot($1.wrist.x - wrist.x, $1.wrist.y - wrist.y) }
            var id: Int
            var score: Double
            if let m = match, hypot(m.wrist.x - wrist.x, m.wrist.y - wrist.y) < 0.25 {
                id = m.id
                score = m.score * 0.7 + vote * 0.3
            } else {
                id = nextID; nextID += 1
                score = vote
            }
            used.insert(id)
            current.append((id, wrist, score))
            let left: Bool? = abs(score) < 0.05 ? nil : score > 0
            found.append(TrackedHand(id: id, points: pts, isLeft: left))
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


private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
