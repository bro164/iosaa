import SceneKit
import UIKit

struct HitInfo {
    var uv: CGPoint
    var distance: Float
    var origin: SIMD3<Float>
    var dir: SIMD3<Float>
}

/// Узел, на который можно навести лазер и «кликнуть» ОК-знаком.
class Interactive: SCNNode {
    var onPress: ((HitInfo) -> Void)?
    var onDrag: ((HitInfo) -> Void)?
    var onRelease: (() -> Void)?
    var planeSize = CGSize.zero
    var hoverEffect = true
    var hovered = false {
        didSet {
            guard hoverEffect, hovered != oldValue else { return }
            simdScale = SIMD3<Float>(repeating: hovered ? 1.08 : 1)
        }
    }

    override init() {
        super.init()
        categoryBitMask = 2
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

final class ButtonNode: Interactive {
    init(width: CGFloat, height: CGFloat, image: UIImage, action: @escaping () -> Void) {
        super.init()
        let g = SCNPlane(width: width, height: height)
        let m = SCNMaterial()
        m.diffuse.contents = image
        m.lightingModel = .constant
        g.materials = [m]
        geometry = g
        planeSize = CGSize(width: width, height: height)
        onPress = { _ in action() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ i: UIImage) { geometry?.firstMaterial?.diffuse.contents = i }
}

class WindowNode: SCNNode {
    var anchor = SCNVector3(0, 1.75, -1.8)
    func willClose() {}
}

enum UI {
    static func render(_ size: CGSize, _ draw: @escaping (CGRect) -> Void) -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = false
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in
            draw(CGRect(origin: .zero, size: size))
        }
    }

    static func text(_ s: String, in r: CGRect, size: CGFloat, color: UIColor = .white) {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: color, .paragraphStyle: p]
        let ns = s as NSString
        let h = min(ns.boundingRect(with: CGSize(width: r.width, height: .greatestFiniteMagnitude),
                                    options: .usesLineFragmentOrigin, attributes: attrs, context: nil).height, r.height)
        ns.draw(in: CGRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h), withAttributes: attrs)
    }

    static func tile(icon: String, title: String, color: UIColor) -> UIImage {
        render(CGSize(width: 256, height: 256)) { r in
            let ctx = UIGraphicsGetCurrentContext()!
            let rect = r.insetBy(dx: 12, dy: 12)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 62)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 5), blur: 12,
                          color: UIColor.black.withAlphaComponent(0.45).cgColor)
            color.setFill(); path.fill()
            ctx.restoreGState()

            ctx.saveGState()
            path.addClip()
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [color.shade(0.28).cgColor, color.shade(-0.3).cgColor] as CFArray,
                               locations: [0, 1])!
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
            UIColor.white.withAlphaComponent(0.16).setFill()
            UIBezierPath(ovalIn: CGRect(x: rect.minX - 40, y: rect.minY - 120, width: rect.width + 80, height: 190)).fill()
            ctx.restoreGState()

            UIColor.white.withAlphaComponent(0.4).setStroke()
            path.lineWidth = 2.5
            path.stroke()
            text(icon, in: CGRect(x: 0, y: 30, width: 256, height: 120), size: 92)
            text(title, in: CGRect(x: 14, y: 164, width: 228, height: 66), size: 30)
        }
    }

    static func pill(_ s: String, size: CGSize, font: CGFloat) -> UIImage {
        label(s, size: size, font: font, bg: UIColor(red: 0.1, green: 0.14, blue: 0.26, alpha: 0.88),
              corner: size.height / 2)
    }

    static func label(_ s: String, size: CGSize, font: CGFloat,
                      bg: UIColor = UIColor(white: 0.1, alpha: 0.9), fg: UIColor = .white,
                      corner: CGFloat = 36) -> UIImage {
        render(size) { r in
            let p = UIBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), cornerRadius: corner)
            bg.setFill(); p.fill()
            text(s, in: r.insetBy(dx: 16, dy: 8), size: font, color: fg)
        }
    }

    static func solid(_ c: UIColor) -> UIImage {
        render(CGSize(width: 8, height: 8)) { r in c.setFill(); UIRectFill(r) }
    }

    static func grid() -> UIImage {
        render(CGSize(width: 128, height: 128)) { r in
            UIColor(red: 0.06, green: 0.07, blue: 0.11, alpha: 1).setFill(); UIRectFill(r)
            UIColor(red: 0.2, green: 0.25, blue: 0.4, alpha: 1).setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 128, height: 2))
            UIRectFill(CGRect(x: 0, y: 0, width: 2, height: 128))
        }
    }
}

extension UIColor {
    /// f > 0 — светлее, f < 0 — темнее.
    func shade(_ f: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ v: CGFloat) -> CGFloat { f >= 0 ? v + (1 - v) * f : v * (1 + f) }
        return UIColor(red: c(r), green: c(g), blue: c(b), alpha: a)
    }
}
