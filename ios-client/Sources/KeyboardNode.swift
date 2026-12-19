import SceneKit
import UIKit

/// Виртуальная клавиатура в 3D (на экране iPhone стерео-режим, поэтому системная клавиатура не видна).
final class KeyboardNode: SCNNode {
    private var text: String
    private let title: String
    private let field = SCNNode(geometry: SCNPlane(width: 1.0, height: 0.1))
    private let done: (String?) -> Void

    init(title: String, initial: String, done: @escaping (String?) -> Void) {
        self.title = title
        self.text = initial
        self.done = done
        super.init()

        let back = SCNNode(geometry: SCNPlane(width: 1.12, height: 0.72))
        let bm = SCNMaterial()
        bm.diffuse.contents = UIColor(white: 0.02, alpha: 0.7)
        bm.lightingModel = .constant
        bm.writesToDepthBuffer = false
        back.geometry?.materials = [bm]
        back.position = SCNVector3(0, 0.0, -0.004)
        addChildNode(back)

        field.geometry?.firstMaterial?.lightingModel = .constant
        field.position = SCNVector3(0, 0.28, 0)
        addChildNode(field)
        redraw()

        let rows = ["1234567890", "qwertyuiop", "asdfghjkl-", "zxcvbnm./:"]
        let pitch: Float = 0.098
        for (r, row) in rows.enumerated() {
            for (c, ch) in row.enumerated() {
                let s = String(ch)
                key(s, w: 0.088, x: (Float(c) - 4.5) * pitch, y: 0.16 - Float(r) * 0.098) { [weak self] in
                    self?.type(s)
                }
            }
        }

        let gray = UIColor(white: 0.2, alpha: 0.95)
        let green = UIColor(red: 0.1, green: 0.55, blue: 0.25, alpha: 1)
        let red = UIColor(red: 0.6, green: 0.15, blue: 0.15, alpha: 1)
        let specials: [(String, Float, UIColor, () -> Void)] = [
            ("⌫", 0.16, gray, { [weak self] in
                if let s = self, !s.text.isEmpty { s.text.removeLast(); s.redraw() } }),
            ("www.", 0.16, gray, { [weak self] in self?.type("www.") }),
            (".com", 0.16, gray, { [weak self] in self?.type(".com") }),
            ("https://", 0.26, gray, { [weak self] in self?.type("https://") }),
            ("OK", 0.16, green, { [weak self] in if let s = self { s.done(s.text) } }),
            ("✕", 0.12, red, { [weak self] in self?.done(nil) })
        ]
        let gap: Float = 0.01
        let total = specials.reduce(0) { $0 + $1.1 } + gap * Float(specials.count - 1)
        var x = -total / 2
        for sp in specials {
            key(sp.0, w: sp.1, x: x + sp.1 / 2, y: 0.16 - 4 * 0.098, color: sp.2, action: sp.3)
            x += sp.1 + gap
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func type(_ s: String) {
        text += s
        redraw()
    }

    private func redraw() {
        field.geometry?.firstMaterial?.diffuse.contents = UI.label(
            "\(title): \(text)▌", size: CGSize(width: 1000, height: 100), font: 46,
            bg: UIColor(red: 0.08, green: 0.12, blue: 0.22, alpha: 0.95))
    }

    private func key(_ label: String, w: Float, x: Float, y: Float,
                     color: UIColor = UIColor(white: 0.16, alpha: 0.95), action: @escaping () -> Void) {
        let img = UI.label(label, size: CGSize(width: CGFloat(w * 2500), height: 220), font: 100, bg: color, corner: 40)
        let b = ButtonNode(width: CGFloat(w), height: 0.088, image: img, action: action)
        b.position = SCNVector3(x, y, 0.002)
        addChildNode(b)
    }
}
