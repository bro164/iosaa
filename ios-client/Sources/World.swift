import SceneKit
import UIKit
import simd

private final class DockDrag {
    var p0 = SIMD3<Float>(0, 0, 0)
    var y0: Float = 0
    var yaw0: Float = 0
}

final class World {
    static let eyeHeight: Float = 1.6
    static let ipd: Float = 0.064

    let scene = SCNScene()
    let head = SCNNode()
    let leftEye = SCNNode()
    let rightEye = SCNNode()
    let dock = SCNNode()

    private let env = SCNNode()                         // пол и колонны — скрываются при включённой камере
    private let cam = SCNNode(geometry: SCNPlane(width: 4, height: 2.25))
    private let clock = SCNNode(geometry: SCNPlane(width: 0.62, height: 0.085))
    private let toast = SCNNode(geometry: SCNPlane(width: 1.3, height: 0.16))
    private var sky: [UIImage] = []
    private var window: WindowNode?
    private var keyboard: KeyboardNode?

    weak var webHost: UIView?
    var onConnect: (() -> Void)?
    var onRecenter: (() -> Void)?
    var handStatus: () -> String = { "" }

    var passthroughOn: Bool { Prefs.passthrough }

    init() {
        buildEnvironment()
        head.position = SCNVector3(0, World.eyeHeight, 0)
        let eyes: [(SCNNode, Float)] = [(leftEye, -World.ipd / 2), (rightEye, World.ipd / 2)]
        for (node, x) in eyes {
            let c = SCNCamera()
            c.zNear = 0.03
            c.zFar = 300
            c.fieldOfView = 95
            c.projectionDirection = .vertical
            node.camera = c
            node.position = SCNVector3(x, 0, 0)
            head.addChildNode(node)
        }
        scene.rootNode.addChildNode(head)

        // «Прозрачный шлем»: картинка с камеры iPhone на расстоянии 3 м, угловой размер равен полю зрения камеры.
        let cm = SCNMaterial()
        cm.diffuse.contents = UIColor.black
        cm.lightingModel = .constant
        cm.writesToDepthBuffer = false
        cam.geometry?.materials = [cm]
        cam.position = SCNVector3(0, 0, -3)
        cam.renderingOrder = -10
        head.addChildNode(cam)

        scene.rootNode.addChildNode(dock)
        clock.geometry?.firstMaterial?.lightingModel = .constant

        toast.geometry?.firstMaterial?.lightingModel = .constant
        toast.position = SCNVector3(0, 2.3, -1.8)
        toast.isHidden = true
        scene.rootNode.addChildNode(toast)

        applyPassthrough()
        rebuildDock()
    }

    // MARK: камера на фоне

    func setPassthrough(_ on: Bool) {
        Prefs.passthrough = on
        applyPassthrough()
    }

    private func applyPassthrough() {
        let on = Prefs.passthrough
        env.isHidden = on
        cam.isHidden = !on
        scene.background.contents = on ? UIColor.black : sky
    }

    func updateCamera(_ img: CGImage, tanH: Float, aspect: Float) {
        guard Prefs.passthrough, let g = cam.geometry as? SCNPlane else { return }
        let asp = max(aspect, 0.5)
        let realH = 2 * 3 * (tanH / asp)                          // реальный угол камеры на расстоянии 3 м
        let fillH = 2 * 3 * tan(Float(52) * Float.pi / 180)       // перекрывает вертикальный угол обзора (95°)
        let hh: Float
        switch Prefs.camMode {
        case 0: hh = realH
        case 1: hh = (realH + fillH) / 2
        default: hh = fillH
        }
        let w = CGFloat(hh * asp), h = CGFloat(hh)
        if abs(g.width - w) > 0.01 || abs(g.height - h) > 0.01 { g.width = w; g.height = h }
        g.firstMaterial?.diffuse.contents = img
    }

    // MARK: окружение (когда камера выключена)

    private func buildEnvironment() {
        let top = UIColor(red: 0.04, green: 0.05, blue: 0.12, alpha: 1)
        let mid = UIColor(red: 0.22, green: 0.26, blue: 0.42, alpha: 1)
        let low = UIColor(red: 0.05, green: 0.06, blue: 0.1, alpha: 1)
        let side = UI.render(CGSize(width: 8, height: 512)) { r in
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [top.cgColor, mid.cgColor, low.cgColor] as CFArray,
                               locations: [0, 0.5, 1])!
            UIGraphicsGetCurrentContext()!.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: r.height), options: [])
        }
        sky = [side, side, UI.solid(top), UI.solid(low), side, side]

        let floor = SCNFloor()
        floor.reflectivity = 0.06
        let fm = SCNMaterial()
        fm.diffuse.contents = UI.grid()
        fm.diffuse.wrapS = .repeat
        fm.diffuse.wrapT = .repeat
        fm.diffuse.contentsTransform = SCNMatrix4MakeScale(80, 80, 1)
        fm.lightingModel = .constant
        floor.materials = [fm]
        let fn = SCNNode(geometry: floor)
        fn.physicsBody = SCNPhysicsBody.static()
        env.addChildNode(fn)

        for i in 0..<10 {
            let a = Float(i) / 10 * 2 * Float.pi
            let p = SCNNode(geometry: SCNCylinder(radius: 0.18, height: 4))
            let pm = SCNMaterial()
            pm.diffuse.contents = UIColor(white: 0.18, alpha: 1)
            pm.lightingModel = .blinn
            p.geometry?.materials = [pm]
            p.position = SCNVector3(6 * sin(a), 2, -6 * cos(a))
            let strip = SCNNode(geometry: SCNBox(width: 0.04, height: 3.6, length: 0.04, chamferRadius: 0))
            let sm = SCNMaterial()
            sm.diffuse.contents = UIColor.cyan
            sm.emission.contents = UIColor.cyan
            sm.lightingModel = .constant
            strip.geometry?.materials = [sm]
            strip.position = SCNVector3(-0.19 * sin(a), 0, 0.19 * cos(a))
            p.addChildNode(strip)
            env.addChildNode(p)
        }
        scene.rootNode.addChildNode(env)

        let l = SCNNode()
        l.light = SCNLight()
        l.light?.type = .omni
        l.light?.intensity = 900
        l.position = SCNVector3(0, 3.5, 0)
        scene.rootNode.addChildNode(l)
        let amb = SCNNode()
        amb.light = SCNLight()
        amb.light?.type = .ambient
        amb.light?.intensity = 350
        amb.light?.color = UIColor(red: 0.5, green: 0.55, blue: 0.8, alpha: 1)
        scene.rootNode.addChildNode(amb)
    }

    // MARK: док

    private func updateClock() {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        clock.geometry?.firstMaterial?.diffuse.contents = UI.pill(
            "Quest VR   ·   \(f.string(from: Date()))", size: CGSize(width: 620, height: 85), font: 38)
    }

    func rebuildDock() {
        dock.removeAllActions()
        dock.childNodes.forEach { $0.removeFromParentNode() }

        struct Item { let icon: String; let title: String; let color: UIColor; let action: () -> Void }
        let blue = UIColor(red: 0.16, green: 0.45, blue: 0.95, alpha: 1)
        let violet = UIColor(red: 0.5, green: 0.32, blue: 0.9, alpha: 1)
        let gray = UIColor(red: 0.36, green: 0.4, blue: 0.5, alpha: 1)
        let teal = UIColor(red: 0.1, green: 0.65, blue: 0.6, alpha: 1)

        var items = [
            Item(icon: "🌐", title: "Браузер", color: blue,
                 action: { [weak self] in if let s = self { s.open(BrowserWindow(world: s, url: "https://www.google.com")) } }),
            Item(icon: "🧊", title: "Песочница", color: violet,
                 action: { [weak self] in if let s = self { s.open(SandboxWindow(world: s)) } }),
            Item(icon: "⚙️", title: "Настройки", color: gray,
                 action: { [weak self] in if let s = self { s.open(SettingsWindow(world: s)) } })
        ]
        for app in Prefs.apps.prefix(5) {
            items.append(Item(icon: String(app.name.prefix(1)).uppercased(), title: app.name, color: teal,
                              action: { [weak self] in if let s = self { s.open(BrowserWindow(world: s, url: app.url)) } }))
        }
        items.append(Item(icon: "➕", title: "Свой URL", color: gray, action: { [weak self] in self?.addApp() }))

        let r: Float = 1.5, step: Float = 0.16, y: Float = 1.05
        let n = items.count
        let span = Float(n) * step + 0.14
        let segs = max(10, Int(span / 0.03))
        let rr = r + 0.03

        // стеклянная дуга + светлые кромки сверху и снизу
        let glass = SCNMaterial()
        glass.diffuse.contents = UIColor(red: 0.07, green: 0.09, blue: 0.17, alpha: 0.55)
        glass.lightingModel = .constant
        glass.isDoubleSided = true
        glass.writesToDepthBuffer = false
        let edge = SCNMaterial()
        edge.diffuse.contents = UIColor(white: 1, alpha: 0.4)
        edge.lightingModel = .constant
        edge.isDoubleSided = true
        edge.writesToDepthBuffer = false
        for k in 0..<segs {
            let a = -span / 2 + (Float(k) + 0.5) * span / Float(segs)
            let w = CGFloat(2 * rr * sin(span / Float(segs) / 2) + 0.004)
            let pieces: [(CGFloat, Float, SCNMaterial)] = [(0.32, 0, glass), (0.006, 0.16, edge), (0.006, -0.16, edge)]
            for (hgt, dy, mat) in pieces {
                let seg = SCNNode(geometry: SCNPlane(width: w, height: hgt))
                seg.geometry?.materials = [mat]
                seg.position = SCNVector3(rr * sin(a), y + dy, -rr * cos(a))
                seg.eulerAngles.y = -a
                dock.addChildNode(seg)
            }
        }

        for (i, it) in items.enumerated() {
            let a = (Float(i) - Float(n - 1) / 2) * step
            let b = ButtonNode(width: 0.2, height: 0.2,
                               image: UI.tile(icon: it.icon, title: it.title, color: it.color), action: it.action)
            b.position = SCNVector3(r * sin(a), y, -r * cos(a))
            b.eulerAngles.y = -a
            dock.addChildNode(b)
        }

        let connect = ButtonNode(
            width: 0.95, height: 0.15,
            image: UI.label("🖥   Подключиться к SteamVR (ПК)", size: CGSize(width: 950, height: 150), font: 52,
                            bg: UIColor(red: 0.1, green: 0.58, blue: 0.3, alpha: 0.96), corner: 75),
            action: { [weak self] in self?.onConnect?() })
        connect.position = SCNVector3(0, y - 0.28, -r)
        dock.addChildNode(connect)

        updateClock()
        clock.position = SCNVector3(0, y + 0.225, -r)
        dock.addChildNode(clock)

        // ручка: схватить ОК-знаком и двигать — меню едет по кругу и вверх/вниз
        let handle = Interactive()
        let hg = SCNPlane(width: 0.34, height: 0.06)
        let hm = SCNMaterial()
        hm.diffuse.contents = UI.pill("⠿   двигать меню", size: CGSize(width: 680, height: 120), font: 48)
        hm.lightingModel = .constant
        hg.materials = [hm]
        handle.geometry = hg
        handle.planeSize = CGSize(width: 0.34, height: 0.06)
        handle.position = SCNVector3(0, y + 0.3, -r)
        let st = DockDrag()
        handle.onPress = { [weak self] h in
            guard let s = self else { return }
            st.p0 = h.origin + h.dir * h.distance
            st.y0 = s.dock.position.y
            st.yaw0 = s.dock.eulerAngles.y
        }
        handle.onDrag = { [weak self] h in
            guard let s = self else { return }
            let p = h.origin + h.dir * h.distance
            s.dock.position.y = max(-0.6, min(0.9, st.y0 + (p.y - st.p0.y)))
            let a0 = atan2(-st.p0.x, -st.p0.z), a1 = atan2(-p.x, -p.z)
            s.dock.eulerAngles.y = st.yaw0 + (a1 - a0)
        }
        dock.addChildNode(handle)

        dock.runAction(.repeatForever(.sequence([.wait(duration: 20), .run { [weak self] _ in self?.updateClock() }])))
    }

    private func addApp() {
        askText("URL приложения", initial: "https://") { [weak self] url in
            var t = url.trimmingCharacters(in: .whitespaces)
            if !t.contains("://") { t = "https://" + t }
            guard let u = URL(string: t), let host = u.host else { return }
            var apps = Prefs.apps
            apps.append(CustomApp(name: host.replacingOccurrences(of: "www.", with: ""), url: t))
            Prefs.apps = apps
            self?.rebuildDock()
        }
    }

    // MARK: окна, клавиатура, уведомления

    func open(_ w: WindowNode) {
        closeWindow()
        window = w
        w.position = w.anchor
        scene.rootNode.addChildNode(w)
    }

    func closeWindow() {
        window?.willClose()
        window?.removeFromParentNode()
        window = nil
    }

    func askText(_ title: String, initial: String, done: @escaping (String) -> Void) {
        keyboard?.removeFromParentNode()
        dock.isHidden = true
        let k = KeyboardNode(title: title, initial: initial) { [weak self] text in
            self?.keyboard?.removeFromParentNode()
            self?.keyboard = nil
            self?.dock.isHidden = false
            if let t = text { done(t) }
        }
        k.position = SCNVector3(0, 1.0, -1.25)
        k.eulerAngles.x = -0.45
        scene.rootNode.addChildNode(k)
        keyboard = k
    }

    func showToast(_ s: String) {
        toast.geometry?.firstMaterial?.diffuse.contents = UI.label(
            s, size: CGSize(width: 1300, height: 160), font: 40,
            bg: UIColor(red: 0.5, green: 0.15, blue: 0.15, alpha: 0.92))
        toast.isHidden = false
        toast.removeAllActions()
        toast.runAction(.sequence([.wait(duration: 6), .hide()]))
    }
}
