import SceneKit
import UIKit
import simd

final class HandsVisual {
    private var roots: [SCNNode] = []
    private var joints: [[SCNNode]] = []
    private var bones: [[SCNNode]] = []
    private var mats: [SCNMaterial] = []
    private let colors: [UIColor] = [
        UIColor(red: 0.3, green: 0.85, blue: 1, alpha: 1),
        UIColor(red: 1, green: 0.62, blue: 0.25, alpha: 1)]

    init(parent: SCNNode) {
        for h in 0..<2 {
            let m = SCNMaterial()
            m.diffuse.contents = colors[h]
            m.lightingModel = .constant
            mats.append(m)
            let root = SCNNode()
            root.isHidden = true
            parent.addChildNode(root)
            var js: [SCNNode] = [], bs: [SCNNode] = []
            for _ in 0..<21 {
                let n = SCNNode(geometry: SCNSphere(radius: 0.0075))
                n.geometry?.firstMaterial = m
                root.addChildNode(n); js.append(n)
            }
            for _ in HandSkeleton.bones {
                let n = SCNNode(geometry: SCNCylinder(radius: 0.0032, height: 1))
                n.geometry?.firstMaterial = m
                root.addChildNode(n); bs.append(n)
            }
            roots.append(root); joints.append(js); bones.append(bs)
        }
    }

    func update(_ states: [HandState]) {
        for h in 0..<2 {
            let s = states[h]
            roots[h].isHidden = !s.tracked
            guard s.tracked else { continue }
            mats[h].diffuse.contents = s.pinching ? UIColor.white : (s.fist ? UIColor.red : colors[h])
            for i in 0..<21 { joints[h][i].simdPosition = s.joints[i] }
            for (k, b) in HandSkeleton.bones.enumerated() {
                let a = s.joints[b.0], c = s.joints[b.1]
                let d = c - a, len = simd_length(d)
                let n = bones[h][k]
                if len < 0.0005 { n.isHidden = true; continue }
                n.isHidden = false
                n.simdPosition = (a + c) * 0.5
                n.simdScale = SIMD3<Float>(1, len, 1)
                n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: d / len)
            }
        }
    }
}
