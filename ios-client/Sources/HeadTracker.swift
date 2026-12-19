import CoreMotion
import simd

final class HeadTracker {
    private let motion = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInteractive
        q.maxConcurrentOperationCount = 1
        return q
    }()
    private let lock = NSLock()
    private var raw = PoseMath.identity
    private var offset = PoseMath.identity
    private var needsCenter = true

    var orientation: simd_quatf {
        lock.lock(); defer { lock.unlock() }
        return (offset * raw).normalized
    }

    func recenter() {
        lock.lock(); needsCenter = true; lock.unlock()
    }

    func start() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 100.0
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] m, _ in
            guard let self = self, let m = m else { return }
            let q = PoseMath.head(from: m.attitude.quaternion)
            self.lock.lock()
            self.raw = q
            if self.needsCenter {
                self.offset = simd_quatf(angle: -PoseMath.yaw(of: q), axis: SIMD3<Float>(0, 1, 0))
                self.needsCenter = false
            }
            self.lock.unlock()
        }
    }
}
