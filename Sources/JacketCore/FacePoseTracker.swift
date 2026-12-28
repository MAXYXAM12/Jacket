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
        public var yawFallbackVerified = false
        public var yawCueTrusted = false
    }

    public let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "Jacket.FacePose", qos: .userInitiated)
    private let faceRequest = VNDetectFaceLandmarksRequest()

    private var lastBox: CGRect?
    private var lastFaceTime = -Double.infinity
    private var displacement = SIMD3<Float>.zero
    private var baselineWidth = 0.0
    private var latestWidth = 0.0
    public var onFrame: (@MainActor (Double, Double, Double, SIMD3<Float>, PoseTiming) -> Void)?
    private var frameSerial: UInt64 = 0
    private var baselineRoll = 0.0
    private var latestRoll = 0.0
    private var rollFilter = OneEuroFilter()
    private var yawResolver = CameraYawResolver()
    private var lastMirror: Bool?
    private var fallbackVerified = false
    private var yawCueTrusted = false
    private var previousTime: Double?

    public var imageOrientation: CGImagePropertyOrientation = .up

    // 可调参数（由 AudioPlayer 写入）
    private let configLock = NSLock()
    private var sensitivity: Double = 1.0
    private var maxYawDeg: Double = 60
    private var softYawLimit = false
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
    private var latestNoseValid = false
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
        s.yawFallbackVerified = fallbackVerified
        s.yawCueTrusted = yawCueTrusted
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
        derivativeCutoff: Double,
        softYawLimit: Bool = false
    ) {
        configLock.lock()
        self.sensitivity = min(max(sensitivity, 0.2), 3)
        self.maxYawDeg = min(max(maxYawDeg, 5), 120)
        self.softYawLimit = softYawLimit
        self.minCutoff = max(minCutoff, 0.05)
        self.beta = max(beta, 0)
        self.derivativeCutoff = max(derivativeCutoff, 0.05)
        configLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.configLock.lock()
            defer { self.configLock.unlock() }
            self.yawFilter.minCutoff = self.minCutoff
            self.yawFilter.beta = self.beta
            self.yawFilter.derivativeCutoff = self.derivativeCutoff
            self.pitchFilter.minCutoff = self.minCutoff
            self.pitchFilter.beta = self.beta
            self.pitchFilter.derivativeCutoff = self.derivativeCutoff
            self.rollFilter.minCutoff = self.minCutoff
            self.rollFilter.beta = self.beta
            self.rollFilter.derivativeCutoff = self.derivativeCutoff
        }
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
            if let connection = videoOutput.connection(with: .video) {
                connection.isEnabled = true
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
            }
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
        queue.async { [weak self] in
            self?.lastBox = nil
            self?.lastFaceTime = -.infinity
            self?.yawFilter.reset()
            self?.pitchFilter.reset()
            self?.rollFilter.reset()
            self?.yawResolver.reset()
            self?.previousTime = nil
            self?.displacement = .zero
        }
        statsLock.lock(); isRunning = false; statsLock.unlock()
        stateLock.lock(); frameSerial &+= 1; latestValid = false; yawCueTrusted = false; stateLock.unlock()
    }

    /// 把当前头位设为零点。返回 false 表示当前没检测到脸。
    public func calibrate() -> Bool {
        stateLock.lock()
        let ok = latestValid && latestNoseValid
        let cx = latestCX, cy = latestCY, nose = latestNose
        if ok {
            frameSerial &+= 1
            yawCueTrusted = false
            baselineRoll = latestRoll
            baselineWidth = latestWidth
            baselineCX = cx; baselineCY = cy; baselineNose = nose; hasBaseline = true
            baselineVisionYaw = latestVisionYaw
            baselineVisionPitch = latestVisionPitch
        }
        stateLock.unlock()
        guard ok else { return false }
        queue.async { [weak self] in
            self?.yawFilter.reset()
            self?.pitchFilter.reset()
            self?.rollFilter.reset()
            self?.yawResolver.reset(keepPolarity:true)
            self?.previousTime = nil
            self?.displacement = .zero
        }
        return true
    }

    public func resetCalibration() {
        stateLock.lock()
        frameSerial &+= 1
        yawCueTrusted = false
        hasBaseline = false
        baselineCX = 0.5; baselineCY = 0.5; baselineNose = 0
        baselineVisionYaw = nil; baselineVisionPitch = nil
        stateLock.unlock()
        queue.async { [weak self] in
            self?.yawFilter.reset()
            self?.pitchFilter.reset()
            self?.rollFilter.reset()
            self?.yawResolver.reset()
            self?.previousTime = nil
            self?.displacement = .zero
        }
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let arrival=CACurrentMediaTime()
        let stamp=CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let pts = session.synchronizationClock?.convertTime(stamp,to:CMClockGetHostTimeClock()).seconds ?? .nan
        let timestamp = pts.isFinite ? pts : CACurrentMediaTime()
        statsLock.lock(); frames += 1; statsLock.unlock()

        // Landmarks already supply a fresh face box. Reuse IoU association
        // instead of running a second Vision object tracker on the same frame.
        let target = timestamp - lastFaceTime > 0.8 ? nil : lastBox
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
            return
        }

        let visionCost=CACurrentMediaTime()-arrival
        let facesFound = (faceRequest.results as? [VNFaceObservation] ?? []).filter { $0.confidence >= 0.35 }
        let selected = Self.choose(boxes:facesFound.map(\.boundingBox), target:target)
        guard let selected else {
            if timestamp - lastFaceTime < 0.35 { return }
            stateLock.lock(); frameSerial &+= 1; latestValid = false; yawCueTrusted = false; stateLock.unlock()
            if lastDetected {
                lastDetected = false
                yawFilter.reset()
                pitchFilter.reset()
                rollFilter.reset()
                // Keep the last reliable yaw during brief landmark loss.
                previousTime = nil
            }
            return
        }
        let face = facesFound[selected]
        lastBox = face.boundingBox; lastFaceTime = timestamp
        statsLock.lock(); faces += 1; statsLock.unlock()
        lastDetected = true

        let box = face.boundingBox
        let mirrored = connection.isVideoMirrored
        if let lastMirror, lastMirror != mirrored { yawResolver.reset(keepPolarity:false) }
        lastMirror=mirrored
        let cx = mirrored ? 1-Double(box.midX) : Double(box.midX)
        let cy = Double(box.midY)
        let nose = noseOffset(face).map { HeadYawCalibration.unmirrored($0,mirrored:mirrored) }
        let visionYaw = face.yaw.map { HeadYawCalibration.unmirrored($0.doubleValue * 180 / Double.pi,mirrored:mirrored) }
        let visionPitch = face.pitch.map { $0.doubleValue * 180 / Double.pi }

        stateLock.lock()
        frameSerial &+= 1
        let serial = frameSerial
        latestValid = true
        latestRoll = HeadYawCalibration.unmirrored((face.roll?.doubleValue ?? 0) * 180.0 / Double.pi,mirrored:mirrored)
        let rollDeg = latestRoll - (hasBaseline ? baselineRoll : 0)
        latestCX = cx; latestCY = cy
        latestWidth = Double(box.width)
        let referenceWidth = hasBaseline ? baselineWidth : 0
        let referenceX = baselineCX
        latestNose = nose ?? 0; latestNoseValid = nose != nil
        latestVisionYaw = visionYaw; latestVisionPitch = visionPitch
        if hasBaseline, baselineVisionYaw == nil, let nose, abs(nose-baselineNose)<0.025, let visionYaw {
            baselineVisionYaw = visionYaw
        }
        let baseVisionYaw = hasBaseline ? baselineVisionYaw : 0
        let baseVisionPitch = hasBaseline ? baselineVisionPitch : 0
        let baseNose = hasBaseline ? baselineNose : 0.0
        let baseCY = hasBaseline ? baselineCY : 0.5
        stateLock.unlock()

        configLock.lock()
        let sens = sensitivity
        let maxYaw = maxYawDeg
        let soft = softYawLimit
        configLock.unlock()

        // 鼻尖偏移 ∝ sin(yaw)。基准未校准时以 0（正脸）为基准。
        let fallback = visionYaw.flatMap { value in baseVisionYaw.map { value - $0 } }
        let dt = min(0.1, max(0.001, timestamp - (previousTime ?? timestamp - 1.0/30)))
        let rawYawDeg = yawResolver.resolve(nose:nose,baseline:baseNose,visionYaw:fallback,dt:dt)
        previousTime = timestamp
        guard yawResolver.last != nil else {
            stateLock.lock(); yawCueTrusted = false; stateLock.unlock()
            return
        }
        let rawPitchDeg = visionPitch.flatMap { value in baseVisionPitch.map { value - $0 } }
            ?? (baseCY - cy) * 2.0 * 40.0
        func limit(_ value: Double) -> Double {
            soft ? SpatialSettings.softLimitedYaw(value, limit: maxYaw) : min(max(value, -maxYaw), maxYaw)
        }
        let scaledYaw = limit(rawYawDeg * sens)
        let filteredYaw = limit(yawFilter.filter(scaledYaw, timestamp: timestamp))
        let filteredPitch = min(max(pitchFilter.filter(rawPitchDeg, timestamp: timestamp), -40), 40)
        let filteredRoll = min(max(rollFilter.filter(rollDeg, timestamp:timestamp), -45), 45)

        stateLock.lock(); latestRawYaw = filteredYaw; fallbackVerified = yawResolver.verified; yawCueTrusted = yawResolver.trustedCue; stateLock.unlock()

        // A calibrated face width is an approximate ruler, not a depth camera.
        // Suppress width changes during large turns to reduce false parallax.
        var targetPosition = SIMD3<Float>.zero
        if referenceWidth > 0.02, box.width > 0.02 {
            let x = -(cx-referenceX)*0.155/referenceWidth
            let y = (cy-baseCY)*0.155/referenceWidth
            let z = (referenceWidth/Double(box.width)-1)*0.6*max(0,1-abs(filteredYaw)/25)
            targetPosition = SIMD3(Float(min(0.12,max(-0.12,x))),Float(min(0.10,max(-0.10,y))),Float(min(0.15,max(-0.15,z))))
        }
        displacement += (targetPosition-displacement)*Float(1 - pow(0.86, dt*30))
        let position = displacement
        let delivery = CACurrentMediaTime()
        let timing=PoseTiming(captured:pts,processing:visionCost,rawYaw:scaledYaw,
                              reliable:yawResolver.trustedCue && face.confidence>=0.65 && nose != nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunningNow, CACurrentMediaTime()-delivery < 0.15 else { return }
            self.stateLock.lock()
            let valid = self.frameSerial == serial && self.latestValid
            self.stateLock.unlock()
            if valid { self.onFrame?(filteredYaw, filteredPitch, filteredRoll, position, timing) }
        }
    }

    /// Retain the continuous landmark cue used in 0.9.5. Rate limit abrupt
    /// changes of estimator when the eyes or nose disappear at large yaw.
    public static func continuousYaw(nose: Double?, baseline: Double, fallback: Double?,
                                     previous: Double?, dt: Double) -> Double {
        let estimate: Double
        if let nose {
            let offset: Double = (nose - baseline) * 1.6
            let bounded: Double = min(0.95, max(-0.95, offset))
            estimate = asin(bounded) * 180.0 / Double.pi
        } else {
            estimate = fallback ?? previous ?? 0
        }
        guard let previous else { return estimate }
        let step = (nose == nil ? 120.0 : 420.0) * min(0.1,max(0.001,dt))
        return previous + min(step,max(-step,estimate-previous))
    }

    /// Reject abrupt jumps to a face that does not overlap the tracked box.
    public static func choose(boxes: [CGRect], target: CGRect?) -> Int? {
        guard let target else {
            return boxes.indices.max { boxes[$0].width*boxes[$0].height < boxes[$1].width*boxes[$1].height }
        }
        var best: Int?, score = 0.08
        for (index,b) in boxes.enumerated() {
            let overlap = b.intersection(target)
            guard !overlap.isNull else { continue }
            let area = overlap.width*overlap.height
            let iou = area/max(1e-8,b.width*b.height+target.width*target.height-area)
            if iou > score { best = index; score = iou }
        }
        return best
    }

    private func noseOffset(_ face: VNFaceObservation) -> Double? {
        guard let landmarks = face.landmarks,
              let leftEye = centroid(landmarks.leftEye),
              let rightEye = centroid(landmarks.rightEye),
              let nose = centroid(landmarks.nose) else { return nil }
        let eyeMid = (Double(leftEye.x) + Double(rightEye.x)) / 2.0
        let eyeDistance = abs(Double(leftEye.x) - Double(rightEye.x))
        guard eyeDistance >= 0.06 else { return nil }
        return (Double(nose.x) - eyeMid) / eyeDistance
    }

    private func centroid(_ region: VNFaceLandmarkRegion2D?) -> CGPoint? {
        guard let points = region?.normalizedPoints, !points.isEmpty else { return nil }
        var sx: CGFloat = 0, sy: CGFloat = 0
        for point in points { sx += point.x; sy += point.y }
        return CGPoint(x: sx / CGFloat(points.count), y: sy / CGFloat(points.count))
    }
}
