import SceneKit
import UIKit
import simd

/// Лучи из рук (лазеры) + клик ОК-знаком. Индекс курсора: 0 — левая рука, 1 — правая.
/// Никаких кликов по наведению или взгляду: кнопка нажимается только ОК-знаком.
final class InputRouter {
    private struct Cursor {
        var down = false
        var target: Interactive?
        var hover: Interactive?
        var uv = CGPoint(x: 0.5, y: 0.5)
        var dist: Float = 1
    }
    private var cur = [Cursor](repeating: Cursor(), count: 2)
    private var reticles: [SCNNode] = []
    private var lasers: [SCNNode] = []
    private let colors: [UIColor] = [UIColor(red: 0.35, green: 0.9, blue: 1, alpha: 1),
                                     UIColor(red: 1, green: 0.65, blue: 0.3, alpha: 1)]
    private unowned let world: World
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    init(world: World) {
        self.world = world
        for c in colors {
            let r = SCNNode(geometry: SCNSphere(radius: 0.011))
            r.geometry?.firstMaterial?.diffuse.contents = c
            r.geometry?.firstMaterial?.lightingModel = .constant
            r.isHidden = true
            world.scene.rootNode.addChildNode(r)
            reticles.append(r)

            let l = SCNNode(geometry: SCNCylinder(radius: 0.0025, height: 1))
            l.geometry?.firstMaterial?.diffuse.contents = c
            l.geometry?.firstMaterial?.lightingModel = .constant
            l.isHidden = true
            world.scene.rootNode.addChildNode(l)
            lasers.append(l)
        }
    }

    private static func interactive(_ n: SCNNode) -> Interactive? {
        var x: SCNNode? = n
        while let y = x {
            if let i = y as? Interactive { return i }
            x = y.parent
        }
        return nil
    }

    func reset() {
        for i in 0..<2 { update(i, origin: nil, dir: nil, down: false) }
    }

    func update(_ i: Int, origin: SIMD3<Float>?, dir: SIMD3<Float>?, down: Bool) {
        var c = cur[i]
        defer { cur[i] = c }
        guard let o = origin, let d = dir else {
            if c.down { c.target?.onRelease?(); c.down = false; c.target = nil }
            c.hover?.hovered = false
            c.hover = nil
            reticles[i].isHidden = true
            lasers[i].isHidden = true
            return
        }
        let opts: [String: Any] = [
            SCNHitTestOption.categoryBitMask.rawValue: 2,
            SCNHitTestOption.searchMode.rawValue: SCNHitTestSearchMode.closest.rawValue]
        let hit = world.scene.rootNode.hitTestWithSegment(from: SCNVector3(o), to: SCNVector3(o + d * 8), options: opts).first

        var target: Interactive?
        var dist: Float = 3
        var end = o + d * 3
        if let h = hit {
            target = InputRouter.interactive(h.node)
            end = h.simdWorldCoordinates
            dist = simd_length(end - o)
            if let t = target, t.planeSize.width > 0, !c.down || t === c.target {
                let l = h.simdLocalCoordinates
                c.uv = CGPoint(x: CGFloat(l.x) / t.planeSize.width + 0.5,
                               y: 0.5 - CGFloat(l.y) / t.planeSize.height)
            }
        }
        reticles[i].isHidden = (hit == nil)
        reticles[i].simdWorldPosition = end
        setLaser(i, from: o, to: end, down: down)

        if !c.down, c.hover !== target {
            c.hover?.hovered = false
            target?.hovered = true
            c.hover = target
        }
        let info = HitInfo(uv: c.uv, distance: c.down ? c.dist : dist, origin: o, dir: d)
        if down && !c.down {
            c.down = true
            c.target = target
            c.dist = dist
            if let t = target {
                haptic.impactOccurred()
                t.onPress?(HitInfo(uv: c.uv, distance: dist, origin: o, dir: d))
            }
        } else if down && c.down {
            c.target?.onDrag?(info)
        } else if !down && c.down {
            c.down = false
            c.target?.onRelease?()
            c.target = nil
        }
    }

    private func setLaser(_ i: Int, from a: SIMD3<Float>, to b: SIMD3<Float>, down: Bool) {
        let v = b - a
        let len = simd_length(v)
        let n = lasers[i]
        guard len > 0.02 else { n.isHidden = true; return }
        n.isHidden = false
        n.simdPosition = (a + b) * 0.5
        n.simdScale = SIMD3<Float>(1, len, 1)
        n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: v / len)
        n.geometry?.firstMaterial?.diffuse.contents = down ? UIColor.white : colors[i]
    }
}
