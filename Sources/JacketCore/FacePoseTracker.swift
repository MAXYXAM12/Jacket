import AVFoundation
import Foundation
import QuartzCore
import Vision

/// One-Euro 滤波器（Casiez et al. 2012）：低频截止随信号速度自适应——
/// 静止时强滤波抑制抖动，快速转头时截止抬高不拖尾。
public struct OneEuroFilter {
    public var minCutoff: Double
    public var beta: Double
    public var derivativeCutoff: Double
    private var xHat: Double = 0
    private var dxHat: Double = 0
    private var lastTime: Double?
    private var initialized = false

    public init(minCutoff: Double = 1.2, beta: Double = 0.02, derivativeCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    public mutating func reset() {
        initialized = false
        lastTime = nil
        xHat = 0
        dxHat = 0
    }

    private func smoothingFactor(_ cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * max(cutoff, 1e-4))
        return 1.0 / (1.0 + tau / dt)
    }

    /// `timestamp` 为秒（单调递增）。
    public mutating func filter(_ value: Double, timestamp: Double) -> Double {
        let dt: Double
        if let lastTime, timestamp > lastTime {
            dt = max(1e-3, timestamp - lastTime)
        } else {
            dt = 1.0 / 60.0
        }
        if !initialized {
            xHat = value
            dxHat = 0
            lastTime = timestamp
            initialized = true
            return value
        }
        let dx = (value - xHat) / dt
        let dAlpha = smoothingFactor(derivativeCutoff, dt: dt)
        dxHat += dAlpha * (dx - dxHat)
        let cutoff = minCutoff + beta * abs(dxHat)
        let xAlpha = smoothingFactor(cutoff, dt: dt)
        xHat += xAlpha * (value - xHat)
        lastTime = timestamp
        return xHat
    }
}

/// Vision 人脸追踪（前置摄像头）：用鼻尖相对双眼中点的偏移 ∝ sin(转角) 估算 yaw，
/// 脸框中心位移估算 pitch，One-Euro 滤波，支持「校准正前方」与状态快照。
public final class FacePoseTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    public struct Snapshot: Sendable {
        public var frames: Int = 0
        public var faces: Int = 0
        public var detected: Bool = false
        public var noseOffset: Double = 0
        public var rawYawDeg: Double = 0
        public var error: String = "—"
    }

    public let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "Jacket.FacePose", qos: .userInitiated)
    private let faceRequest = VNDetectFaceLandmarksRequest()

    public var onPose: ((Double, Double, Double) -> Void)?
    public var imageOrientation: CGImagePropertyOrientation = .up

    // 可调参数（由 AudioPlayer 写入）
    private let configLock = NSLock()
    private var sensitivity: Double = 1.0
    private var maxYawDeg: Double = 60
    private var minCutoff: Double = 1.2
    private var beta: Double = 0.02
    private var derivativeCutoff: Double = 1.0

    // 运行状态
    private var isRunning = false
    private var configured = false
    private var frames = 0
    private var faces = 0
    private var lastError = "—"
    private let statsLock = NSLock()

    // 校准基线 / 最新人脸
    private var baselineCX = 0.5
    private var baselineCY = 0.5
    private var baselineNose = 0.0
    private var baselineVisionYaw: Double?
    private var baselineVisionPitch: Double?
    private var hasBaseline = false
    private var latestValid = false
    private var latestCX = 0.5
    private var latestCY = 0.5
    private var latestNose = 0.0
    private var latestVisionYaw: Double?
    private var latestVisionPitch: Double?
    private var latestRawYaw = 0.0
    private let stateLock = NSLock()

    // 滤波
    private var yawFilter = OneEuroFilter()
    private var pitchFilter = OneEuroFilter()
    private var lastDetected = false

    public var isRunningNow: Bool {
        statsLock.lock(); defer { statsLock.unlock() }
        return isRunning
    }

    public var snapshot: Snapshot {
        statsLock.lock()
        var s = Snapshot()
        s.frames = frames
        s.faces = faces
        s.error = lastError
        statsLock.unlock()
        stateLock.lock()
        s.detected = latestValid
        s.noseOffset = latestNose
        s.rawYawDeg = latestRawYaw
        stateLock.unlock()
        return s
    }

    public static var cameraAuthorizationText: String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return "已授权"
        case .denied, .restricted: return "权限被拒绝"
        case .notDetermined: return "尚未授权"
        @unknown default: return "未知"
        }
    }

    public func configure(
        sensitivity: Double,
        maxYawDeg: Double,
        minCutoff: Double,
        beta: Double,
        derivativeCutoff: Double
    ) {
        configLock.lock()
        self.sensitivity = min(max(sensitivity, 0.2), 3)
        self.maxYawDeg = min(max(maxYawDeg, 5), 120)
        self.minCutoff = max(minCutoff, 0.05)
        self.beta = max(beta, 0)
        self.derivativeCutoff = max(derivativeCutoff, 0.05)
        configLock.unlock()
        yawFilter.minCutoff = self.minCutoff
        yawFilter.beta = self.beta
        yawFilter.derivativeCutoff = self.derivativeCutoff
        pitchFilter.minCutoff = self.minCutoff
        pitchFilter.beta = self.beta
        pitchFilter.derivativeCutoff = self.derivativeCutoff
    }

    public func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    /// 幂等配置 + 启动。重复调用安全（关闭后再开不会重复 addInput）。
    public func start() throws {
        guard !isRunning else { return }
        if !configured {
            session.beginConfiguration()
            if session.canSetSessionPreset(.medium) { session.sessionPreset = .medium }
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera, .external],
                mediaType: .video,
                position: .front
            )
            guard let camera = discovery.devices.first ?? AVCaptureDevice.default(for: .video) else {
                session.commitConfiguration()
                throw NSError(domain: "Jacket.Spatial", code: 10,
                              userInfo: [NSLocalizedDescriptionKey: "没有找到摄像头"])
            }
            let input = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                throw NSError(domain: "Jacket.Spatial", code: 11,
                              userInfo: [NSLocalizedDescriptionKey: "无法添加摄像头输入"])
            }
            session.addInput(input)
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            guard session.canAddOutput(videoOutput) else {
                session.commitConfiguration()
                throw NSError(domain: "Jacket.Spatial", code: 12,
                              userInfo: [NSLocalizedDescriptionKey: "无法添加视频输出"])
            }
            session.addOutput(videoOutput)
            videoOutput.setSampleBufferDelegate(self, queue: queue)
            if let connection = videoOutput.connection(with: .video) { connection.isEnabled = true }
            session.commitConfiguration()
            configured = true
        }
        statsLock.lock()
        frames = 0; faces = 0; lastError = "—"
        isRunning = true
        statsLock.unlock()
        session.startRunning()
    }

    public func stop() {
        guard isRunning || session.isRunning else { return }
        session.stopRunning()
        statsLock.lock(); isRunning = false; statsLock.unlock()
        stateLock.lock(); latestValid = false; stateLock.unlock()
    }

    /// 把当前头位设为零点。返回 false 表示当前没检测到脸。
    public func calibrate() -> Bool {
        stateLock.lock()
        let ok = latestValid
        let cx = latestCX, cy = latestCY, nose = latestNose
        if ok {
            baselineCX = cx; baselineCY = cy; baselineNose = nose; hasBaseline = true
            baselineVisionYaw = latestVisionYaw
            baselineVisionPitch = latestVisionPitch
        }
        stateLock.unlock()
        guard ok else { return false }
        yawFilter.reset()
        pitchFilter.reset()
        return true
    }

    public func resetCalibration() {
        stateLock.lock()
        hasBaseline = false
        baselineCX = 0.5; baselineCY = 0.5; baselineNose = 0
        baselineVisionYaw = nil; baselineVisionPitch = nil
        stateLock.unlock()
        yawFilter.reset()
        pitchFilter.reset()
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let timestamp = pts.isFinite ? pts : CACurrentMediaTime()
        statsLock.lock(); frames += 1; statsLock.unlock()

        let handler = VNImageRequestHandler(
            cmSampleBuffer: sampleBuffer,
            orientation: imageOrientation,
            options: [:]
        )
        do {
            try handler.perform([faceRequest])
            statsLock.lock(); lastError = "OK"; statsLock.unlock()
        } catch {
            statsLock.lock(); lastError = String(describing: error); statsLock.unlock()
        }

        guard let face = faceRequest.results?.first as? VNFaceObservation else {
            stateLock.lock(); latestValid = false; stateLock.unlock()
            if lastDetected {
                lastDetected = false
                yawFilter.reset()
                pitchFilter.reset()
            }
            return
        }
        statsLock.lock(); faces += 1; statsLock.unlock()
        lastDetected = true

        let box = face.boundingBox
        let cx = Double(box.midX)
        let cy = Double(box.midY)
        let nose = noseOffset(face)
        let visionYaw = face.yaw.map { $0.doubleValue * 180 / Double.pi }
        let visionPitch = face.pitch.map { $0.doubleValue * 180 / Double.pi }

        stateLock.lock()
        latestValid = true
        latestCX = cx; latestCY = cy
        if let nose { latestNose = nose }
        latestVisionYaw = visionYaw; latestVisionPitch = visionPitch
        let baseVisionYaw = hasBaseline ? baselineVisionYaw : 0
        let baseVisionPitch = hasBaseline ? baselineVisionPitch : 0
        let baseNose = hasBaseline ? baselineNose : 0.0
        let baseCY = hasBaseline ? baselineCY : 0.5
        stateLock.unlock()

        configLock.lock()
        let sens = sensitivity
        let maxYaw = maxYawDeg
        configLock.unlock()

        // 鼻尖偏移 ∝ sin(yaw)。基准未校准时以 0（正脸）为基准。
        let rel = (nose ?? baseNose) - baseNose
        let rawYawDeg = visionYaw.flatMap { value in baseVisionYaw.map { value - $0 } }
            ?? asin(min(max(rel * 1.6, -0.95), 0.95)) * 180.0 / Double.pi
        let rawPitchDeg = visionPitch.flatMap { value in baseVisionPitch.map { value - $0 } }
            ?? (baseCY - cy) * 2.0 * 40.0
        let rollDeg = (face.roll?.doubleValue ?? 0) * 180.0 / Double.pi

        let scaledYaw = min(max(rawYawDeg * sens, -maxYaw), maxYaw)
        let filteredYaw = min(max(yawFilter.filter(scaledYaw, timestamp: timestamp), -maxYaw), maxYaw)
        let filteredPitch = min(max(pitchFilter.filter(rawPitchDeg, timestamp: timestamp), -40), 40)
        let filteredRoll = min(max(rollDeg, -45), 45)

        stateLock.lock(); latestRawYaw = filteredYaw; stateLock.unlock()

        let callback = onPose
        DispatchQueue.main.async {
            callback?(filteredYaw, filteredPitch, filteredRoll)
        }
    }

    /// 鼻尖相对双眼中点 x 的偏移，归一化到眼距。正脸≈0，左右转头符号相反。
    private func noseOffset(_ face: VNFaceObservation) -> Double? {
        guard let landmarks = face.landmarks,
              let leftEye = centroid(landmarks.leftEye),
              let rightEye = centroid(landmarks.rightEye),
              let nose = centroid(landmarks.nose) else { return nil }
        let eyeMid = (Double(leftEye.x) + Double(rightEye.x)) / 2.0
        let eyeDistance = max(abs(Double(leftEye.x) - Double(rightEye.x)), 0.001)
        return (Double(nose.x) - eyeMid) / eyeDistance
    }

    private func centroid(_ region: VNFaceLandmarkRegion2D?) -> CGPoint? {
        guard let points = region?.normalizedPoints, !points.isEmpty else { return nil }
        var sx: CGFloat = 0, sy: CGFloat = 0
        for point in points { sx += point.x; sy += point.y }
        return CGPoint(x: sx / CGFloat(points.count), y: sy / CGFloat(points.count))
    }
}
