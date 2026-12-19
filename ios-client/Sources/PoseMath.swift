import CoreMotion
import simd

enum PoseMath {
    static let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

    /// CoreMotion (Z вверх) -> OpenVR (Y вверх, -Z вперёд)
    static let cmToVR = simd_quatf(angle: -Float.pi / 2, axis: SIMD3<Float>(1, 0, 0))

    /// Система координат телефона (LandscapeRight) -> система головы (X вправо, Y вверх, -Z вперёд).
    static let deviceToHead = simd_quatf(simd_float3x3(columns: (
        SIMD3<Float>(0, -1, 0), SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, 1))))

    static func head(from q: CMQuaternion) -> simd_quatf {
        let d = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
        return (cmToVR * d * deviceToHead).normalized
    }

    static func yaw(of q: simd_quatf) -> Float {
        let f = q.act(SIMD3<Float>(0, 0, -1))
        return atan2(-f.x, -f.z)
    }

    static func lookRotation(forward f: SIMD3<Float>, up: SIMD3<Float> = SIMD3<Float>(0, 1, 0)) -> simd_quatf {
        let z = simd_normalize(-f)
        var x = simd_cross(up, z)
        if simd_length(x) < 1e-4 { x = SIMD3<Float>(1, 0, 0) }
        x = simd_normalize(x)
        let y = simd_cross(z, x)
        return simd_quatf(simd_float3x3(columns: (x, y, z)))
    }
}
