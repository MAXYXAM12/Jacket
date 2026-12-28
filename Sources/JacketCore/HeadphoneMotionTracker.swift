import CoreMotion
import Foundation
import QuartzCore

/// AirPods 头部运动追踪（CMHeadphoneMotionManager，macOS 14+）。
/// 作为 Vision 摄像头追踪之外的备选姿态源：需要佩戴支持头部追踪的 AirPods。
public final class HeadphoneMotionTracker: NSObject {

    public var onPose: ((Double, Double, Double, PoseTiming) -> Void)?

    private let manager = CMHeadphoneMotionManager()
    private var referenceAttitude: CMAttitude?
    private var yawFilter = OneEuroFilter()
    private var pitchFilter = OneEuroFilter()
    private var rollFilter = OneEuroFilter()

    private let lock = NSLock()
    private var sensitivity: Double = 1.0
    private var maxYawDeg: Double = 60
    private var softYawLimit = false
    private var minCutoff: Double = 1.2
    private var beta: Double = 0.02
    private var derivativeCutoff: Double = 1.0
    private var lastError: String?
    private var lastPose: (Double, Double, Double) = (0, 0, 0)

    public var isAvailable: Bool { manager.isDeviceMotionAvailable }
    public var isRunning: Bool { manager.isDeviceMotionActive }

    public var statusText: String {
        lock.lock(); defer { lock.unlock() }
        if let lastError { return lastError }
        if manager.isDeviceMotionActive { return "AirPods 头追已开启" }
        if manager.isDeviceMotionAvailable { return "AirPods 头追待启动" }
        return "未检测到支持头部追踪的 AirPods"
    }

    public func configure(
        sensitivity: Double,
        maxYawDeg: Double,
        minCutoff: Double,
        beta: Double,
        derivativeCutoff: Double,
        softYawLimit: Bool = false
    ) {
        lock.lock()
        self.sensitivity = min(max(sensitivity, 0.2), 3)
        self.maxYawDeg = min(max(maxYawDeg, 10), 120)
        self.softYawLimit = softYawLimit
        self.minCutoff = max(minCutoff, 0.05)
        self.beta = max(beta, 0)
        self.derivativeCutoff = max(derivativeCutoff, 0.05)
        lock.unlock()
        configureFilters()
    }

    private func configureFilters() {
        lock.lock()
        let values = (minCutoff, beta, derivativeCutoff)
        lock.unlock()
        yawFilter.minCutoff = values.0; yawFilter.beta = values.1; yawFilter.derivativeCutoff = values.2
        pitchFilter.minCutoff = values.0; pitchFilter.beta = values.1; pitchFilter.derivativeCutoff = values.2
        rollFilter.minCutoff = values.0; rollFilter.beta = values.1; rollFilter.derivativeCutoff = values.2
    }

    public func start() {
        guard !manager.isDeviceMotionActive else { return }
        guard manager.isDeviceMotionAvailable else {
            lock.lock(); lastError = "未检测到支持头部追踪的 AirPods"; lock.unlock()
            return
        }
        referenceAttitude = nil
        yawFilter.reset(); pitchFilter.reset(); rollFilter.reset()
        lock.lock(); lastError = nil; lock.unlock()
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            guard let self else { return }
            if let error {
                self.lock.lock(); self.lastError = "AirPods 运动更新错误：\(error.localizedDescription)"; self.lock.unlock()
                return
            }
            self.handle(motion)
        }
    }

    public func stop() {
        if manager.isDeviceMotionActive { manager.stopDeviceMotionUpdates() }
        referenceAttitude = nil
    }

    /// 把当前头位设为零点。
    @discardableResult
    public func calibrateZero() -> Bool {
        guard let motion = manager.deviceMotion else { return false }
        referenceAttitude = motion.attitude.copy() as? CMAttitude
        yawFilter.reset(); pitchFilter.reset(); rollFilter.reset()
        return true
    }

    private func handle(_ motion: CMDeviceMotion?) {
        guard let motion else { return }
        let attitude = motion.attitude.copy() as? CMAttitude ?? motion.attitude
        if referenceAttitude == nil {
            referenceAttitude = motion.attitude.copy() as? CMAttitude
        }
        if let referenceAttitude {
            attitude.multiply(byInverseOf: referenceAttitude)
        }
        // Keep Core Motion raw yaw here. SpatialRenderer converts the sensor
        // convention into AVAudio3DAngularOrientation (positive = right).
        // A guided right-turn check can override the mapping for this source.
        let yawDeg = attitude.yaw * 180.0 / Double.pi
        let pitchDeg = attitude.pitch * 180.0 / Double.pi
        let rollDeg = attitude.roll * 180.0 / Double.pi

        lock.lock()
        let sens = sensitivity
        let maxYaw = maxYawDeg
        let soft = softYawLimit
        lock.unlock()

        func limit(_ value: Double) -> Double {
            soft ? SpatialSettings.softLimitedYaw(value, limit: maxYaw) : min(max(value, -maxYaw), maxYaw)
        }
        let timestamp = motion.timestamp.isFinite ? motion.timestamp : CACurrentMediaTime()
        let clampedYaw = limit(yawDeg * sens)
        let yaw = limit(yawFilter.filter(clampedYaw, timestamp: timestamp))
        let pitch = min(max(pitchFilter.filter(pitchDeg, timestamp: timestamp), -45), 45)
        let roll = min(max(rollFilter.filter(rollDeg, timestamp: timestamp), -45), 45)
        lock.lock(); lastPose = (yaw, pitch, roll); lock.unlock()

        let callback = onPose
        callback?(yaw, pitch, roll, PoseTiming(captured:motion.timestamp,processing:0,rawYaw:clampedYaw,reliable:true))
    }
}
