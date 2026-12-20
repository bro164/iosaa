import Foundation
import simd

/// Фильтр One Euro: гасит дрожание при медленных движениях и не добавляет задержку при быстрых.
struct OneEuro {
    var minCutoff: Float
    var beta: Float
    private var dCutoff: Float = 1
    private var x: Float?
    private var dx: Float = 0
    private var t: Double?

    init(minCutoff: Float, beta: Float) {
        self.minCutoff = minCutoff
        self.beta = beta
    }

    private func alpha(_ cutoff: Float, _ dt: Float) -> Float {
        let tau = 1 / (2 * Float.pi * cutoff)
        return 1 / (1 + tau / dt)
    }

    mutating func filter(_ v: Float, at time: Double) -> Float {
        guard let px = x, let pt = t else { x = v; t = time; return v }
        let dt = Float(max(time - pt, 1e-3))
        let ad = alpha(dCutoff, dt)
        dx = ad * ((v - px) / dt) + (1 - ad) * dx
        let a = alpha(minCutoff + beta * abs(dx), dt)
        let r = a * v + (1 - a) * px
        x = r
        t = time
        return r
    }

    mutating func reset() { x = nil; t = nil; dx = 0 }
}

/// Для точки в 3D: по глубине (Z) сглаживаем сильнее — она у камеры телефона самая шумная.
struct OneEuro3 {
    private var fx: OneEuro
    private var fy: OneEuro
    private var fz: OneEuro

    init(minCutoff: Float, beta: Float, depthCutoff: Float) {
        fx = OneEuro(minCutoff: minCutoff, beta: beta)
        fy = OneEuro(minCutoff: minCutoff, beta: beta)
        fz = OneEuro(minCutoff: depthCutoff, beta: beta * 0.5)
    }

    mutating func filter(_ v: SIMD3<Float>, at t: Double) -> SIMD3<Float> {
        SIMD3<Float>(fx.filter(v.x, at: t), fy.filter(v.y, at: t), fz.filter(v.z, at: t))
    }

    mutating func reset() { fx.reset(); fy.reset(); fz.reset() }
}
