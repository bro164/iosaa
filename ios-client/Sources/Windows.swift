import SceneKit
import UIKit
import WebKit
import simd

private func panel(_ w: CGFloat, _ h: CGFloat, alpha: CGFloat = 0.78) -> SCNNode {
    let n = SCNNode(geometry: SCNPlane(width: w, height: h))
    let m = SCNMaterial()
    m.diffuse.contents = UIColor(white: 0.03, alpha: alpha)
    m.lightingModel = .constant
    m.writesToDepthBuffer = false
    n.geometry?.materials = [m]
    return n
}

private final class WinDrag {
    var p0 = SIMD3<Float>(0, 0, 0)
    var w0 = SIMD3<Float>(0, 0, 0)
}

extension WindowNode {
    /// Полоска сверху окна: схватить ОК-знаком и двигать, окно всегда поворачивается лицом к пользователю.
    func addHandle(title: String, y: Float, width: CGFloat = 0.7) {
        let h = Interactive()
        let g = SCNPlane(width: width, height: 0.075)
        let m = SCNMaterial()
        m.diffuse.contents = UI.pill("⠿   \(title)  ·  двигать", size: CGSize(width: width * 1000, height: 75), font: 34)
        m.lightingModel = .constant
        g.materials = [m]
        h.geometry = g
        h.planeSize = CGSize(width: width, height: 0.075)
        h.position = SCNVector3(0, y, 0.002)
        let st = WinDrag()
        h.onPress = { [weak self] hit in
            guard let s = self else { return }
            st.p0 = hit.origin + hit.dir * hit.distance
            st.w0 = s.simdPosition
        }
        h.onDrag = { [weak self] hit in
            guard let s = self else { return }
            let p = hit.origin + hit.dir * hit.distance
            var pos = st.w0 + (p - st.p0)
            pos.y = max(0.6, min(2.6, pos.y))
            s.simdPosition = pos
            s.eulerAngles.y = atan2(-pos.x, -pos.z)   // лицом к голове (0, 1.6, 0)
        }
        addChildNode(h)
    }
}

// MARK: - Браузер (WKWebView → текстура)

final class BrowserWindow: WindowNode {
    private static let size = CGSize(width: 1280, height: 720)
    private let web: WKWebView
    private let screen = Interactive()
    private weak var world: World?
    private var timer: Timer?
    private var busy = false
    private var pressUV = CGPoint.zero
    private var lastUV = CGPoint.zero
    private var moved: CGFloat = 0

    init(world: World, url: String) {
        self.world = world
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        web = WKWebView(frame: CGRect(origin: .zero, size: BrowserWindow.size), configuration: cfg)
        super.init()

        web.alpha = 0.02
        web.isUserInteractionEnabled = false
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        world.webHost?.insertSubview(web, at: 0)

        let bezel = panel(1.65, 0.95, alpha: 0.9)
        bezel.position = SCNVector3(0, 0, -0.004)
        addChildNode(bezel)
        addHandle(title: "Браузер", y: 0.53)

        let g = SCNPlane(width: 1.6, height: 0.9)
        let m = SCNMaterial()
        m.diffuse.contents = UIColor.black
        m.lightingModel = .constant
        g.materials = [m]
        screen.geometry = g
        screen.planeSize = CGSize(width: 1.6, height: 0.9)
        screen.hoverEffect = false
        screen.onPress = { [weak self] h in self?.pressUV = h.uv; self?.lastUV = h.uv; self?.moved = 0 }
        screen.onDrag = { [weak self] h in
            guard let s = self else { return }
            let dx = h.uv.x - s.lastUV.x, dy = h.uv.y - s.lastUV.y
            s.moved += abs(dx) + abs(dy)
            if s.moved > 0.02 {
                s.web.evaluateJavaScript("window.scrollBy(\(-dx * 1280 * 1.5), \(-dy * 720 * 1.5))", completionHandler: nil)
            }
            s.lastUV = h.uv
        }
        screen.onRelease = { [weak self] in
            guard let s = self, s.moved <= 0.02 else { return }
            s.click(s.pressUV)
        }
        addChildNode(screen)

        let tools: [(String, () -> Void)] = [
            ("◀", { [weak self] in self?.web.goBack() }),
            ("▶", { [weak self] in self?.web.goForward() }),
            ("⟳", { [weak self] in self?.web.reload() }),
            ("🏠", { [weak self] in self?.navigate("https://www.google.com") }),
            ("URL", { [weak self] in self?.askURL() }),
            ("⌨", { [weak self] in self?.askInput() }),
            ("⏎", { [weak self] in self?.submit() }),
            ("✕", { [weak self] in self?.world?.closeWindow() })
        ]
        for (i, t) in tools.enumerated() {
            let b = ButtonNode(width: 0.18, height: 0.1,
                               image: UI.label(t.0, size: CGSize(width: 360, height: 200), font: 90,
                                               bg: UIColor(white: 0.16, alpha: 0.95)),
                               action: t.1)
            b.position = SCNVector3(-0.7 + Float(i) * 0.2, -0.56, 0.002)
            addChildNode(b)
        }

        navigate(url)
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.snapshot() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func willClose() {
        timer?.invalidate(); timer = nil
        web.stopLoading()
        web.removeFromSuperview()
    }

    func navigate(_ s: String) {
        var t = s.trimmingCharacters(in: .whitespaces)
        if !t.contains("://") { t = "https://" + t }
        if let u = URL(string: t) { web.load(URLRequest(url: u)) }
    }

    private func snapshot() {
        guard !busy else { return }
        busy = true
        let c = WKSnapshotConfiguration()
        c.snapshotWidth = 1280
        web.takeSnapshot(with: c) { [weak self] img, _ in
            self?.busy = false
            if let img = img { self?.screen.geometry?.firstMaterial?.diffuse.contents = img }
        }
    }

    private func click(_ uv: CGPoint) {
        let x = Int(uv.x * 1280), y = Int(uv.y * 720)
        let js = "(function(x,y){var e=document.elementFromPoint(x,y);if(!e)return;"
            + "['mousedown','mouseup','click'].forEach(function(t){e.dispatchEvent(new MouseEvent(t,{bubbles:true,cancelable:true,view:window,clientX:x,clientY:y}));});"
            + "if(e.focus)e.focus();})(\(x),\(y))"
        web.evaluateJavaScript(js, completionHandler: nil)
    }

    private func askURL() {
        world?.askText("Адрес", initial: web.url?.absoluteString ?? "https://") { [weak self] t in self?.navigate(t) }
    }

    private func askInput() {
        world?.askText("Текст", initial: "") { [weak self] t in
            guard let data = try? JSONEncoder().encode(t), let lit = String(data: data, encoding: .utf8) else { return }
            let js = "(function(t){var e=document.activeElement;if(e&&('value' in e)){e.value=t;"
                + "e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));}})(\(lit))"
            self?.web.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func submit() {
        let js = "(function(){var e=document.activeElement;if(e&&e.form){if(e.form.requestSubmit){e.form.requestSubmit();}else{e.form.submit();}}})()"
        web.evaluateJavaScript(js, completionHandler: nil)
    }
}

// MARK: - 3D-песочница

final class SandboxWindow: WindowNode {
    private final class Grab {
        var dist: Float = 1
        var last = SIMD3<Float>.zero
        var vel = SIMD3<Float>.zero
        var t = CACurrentMediaTime()
    }
    private weak var world: World?
    private var objects: [SCNNode] = []

    init(world: World) {
        self.world = world
        super.init()
        anchor = SCNVector3(0, 0, -1.6)

        let table = SCNNode(geometry: SCNBox(width: 1.4, height: 0.05, length: 0.8, chamferRadius: 0.01))
        let tm = SCNMaterial()
        tm.diffuse.contents = UIColor(red: 0.45, green: 0.3, blue: 0.18, alpha: 1)
        tm.lightingModel = .blinn
        table.geometry?.materials = [tm]
        table.position = SCNVector3(0, 0.75, 0)
        table.physicsBody = SCNPhysicsBody.static()
        addChildNode(table)
        for sx: Float in [-0.65, 0.65] {
            for sz: Float in [-0.35, 0.35] {
                let leg = SCNNode(geometry: SCNBox(width: 0.06, height: 0.75, length: 0.06, chamferRadius: 0))
                leg.geometry?.materials = [tm]
                leg.position = SCNVector3(sx, 0.375, sz)
                addChildNode(leg)
            }
        }

        let items: [(String, UIColor, () -> Void)] = [
            ("Куб", UIColor(red: 0.13, green: 0.42, blue: 0.9, alpha: 1), { [weak self] in self?.spawn(sphere: false) }),
            ("Шар", UIColor(red: 0.45, green: 0.3, blue: 0.85, alpha: 1), { [weak self] in self?.spawn(sphere: true) }),
            ("Сброс", UIColor(red: 0.5, green: 0.35, blue: 0.1, alpha: 1), { [weak self] in self?.clear() }),
            ("✕", UIColor(red: 0.6, green: 0.15, blue: 0.15, alpha: 1), { [weak self] in self?.world?.closeWindow() })
        ]
        for (i, it) in items.enumerated() {
            let b = ButtonNode(width: 0.26, height: 0.12,
                               image: UI.label(it.0, size: CGSize(width: 520, height: 240), font: 90, bg: it.1),
                               action: it.2)
            b.position = SCNVector3(-0.42 + Float(i) * 0.28, 1.3, 0.55)
            addChildNode(b)
        }
        spawn(sphere: false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func spawn(sphere: Bool) {
        let n = Interactive()
        n.hoverEffect = false
        let geo: SCNGeometry = sphere ? SCNSphere(radius: 0.07) : SCNBox(width: 0.12, height: 0.12, length: 0.12, chamferRadius: 0.01)
        let m = SCNMaterial()
        m.diffuse.contents = UIColor(hue: CGFloat.random(in: 0...1), saturation: 0.6, brightness: 0.95, alpha: 1)
        m.lightingModel = .blinn
        geo.materials = [m]
        n.geometry = geo
        n.position = SCNVector3(Float.random(in: -0.4...0.4), 1.25, Float.random(in: -0.2...0.2))
        n.physicsBody = SCNPhysicsBody.dynamic()
        n.physicsBody?.mass = 0.4
        n.physicsBody?.restitution = 0.35

        let g = Grab()
        n.onPress = { [weak n] h in
            guard let n = n else { return }
            g.dist = h.distance
            g.last = n.simdWorldPosition
            g.vel = .zero
            g.t = CACurrentMediaTime()
            n.physicsBody?.type = .kinematic
        }
        n.onDrag = { [weak n] h in
            guard let n = n else { return }
            let target = h.origin + h.dir * g.dist
            let now = CACurrentMediaTime()
            let dt = Float(max(now - g.t, 0.001))
            g.vel = g.vel * 0.6 + ((target - g.last) / dt) * 0.4
            g.last = target; g.t = now
            n.simdWorldPosition = target
        }
        n.onRelease = { [weak n] in
            guard let n = n else { return }
            n.physicsBody?.type = .dynamic
            n.physicsBody?.velocity = SCNVector3(g.vel.x, g.vel.y, g.vel.z)
        }
        addChildNode(n)
        objects.append(n)
        if objects.count > 40 { objects.removeFirst().removeFromParentNode() }
    }

    private func clear() {
        objects.forEach { $0.removeFromParentNode() }
        objects.removeAll()
    }
}

// MARK: - Настройки

final class SettingsWindow: WindowNode {
    private unowned let world: World
    private let info = SCNNode(geometry: SCNPlane(width: 1.2, height: 0.4))
    private var passBtn: ButtonNode?
    private var sizeBtn: ButtonNode?

    init(world: World) {
        self.world = world
        super.init()
        let bg = panel(1.34, 1.2)
        bg.position = SCNVector3(0, -0.04, -0.004)
        addChildNode(bg)
        addHandle(title: "Настройки", y: 0.64)

        info.geometry?.firstMaterial?.lightingModel = .constant
        info.position = SCNVector3(0, 0.36, 0)
        addChildNode(info)

        func btn(_ x: Float, _ y: Float, _ a: @escaping () -> Void) -> ButtonNode {
            let b = ButtonNode(width: 0.58, height: 0.14, image: UI.solid(.clear), action: a)
            b.position = SCNVector3(x, y, 0.002)
            addChildNode(b)
            return b
        }
        _ = btn(-0.31, 0.06) { [weak self] in
            guard let s = self else { return }
            s.world.askText("IP адрес ПК", initial: Prefs.host) { t in
                Prefs.host = t.trimmingCharacters(in: .whitespaces)
                s.refresh()
            }
        }.also { $0.setImage(SettingsWindow.button("Изменить IP ПК")) }
        _ = btn(0.31, 0.06) { [weak self] in
            self?.world.onRecenter?()
            self?.world.showToast("Вид отцентрирован")
        }.also { $0.setImage(SettingsWindow.button("Центрировать вид")) }
        passBtn = btn(-0.31, -0.12) { [weak self] in
            guard let s = self else { return }
            s.world.setPassthrough(!s.world.passthroughOn)
            s.refresh()
        }
        sizeBtn = btn(0.31, -0.12) { [weak self] in
            Prefs.camMode = (Prefs.camMode + 1) % 3
            self?.refresh()
        }
        _ = btn(-0.31, -0.3) { [weak self] in
            Prefs.apps = []
            self?.world.rebuildDock()
        }.also { $0.setImage(SettingsWindow.button("Сбросить свои приложения")) }
        _ = btn(0.31, -0.3) { [weak self] in
            self?.world.closeWindow()
        }.also { $0.setImage(SettingsWindow.button("Закрыть", color: UIColor(red: 0.6, green: 0.15, blue: 0.15, alpha: 1))) }

        refresh()
        runAction(.repeatForever(.sequence([.wait(duration: 1), .run { [weak self] _ in self?.refresh() }])))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func button(_ t: String, color: UIColor = UIColor(white: 0.22, alpha: 0.96)) -> UIImage {
        UI.label(t, size: CGSize(width: 580, height: 140), font: 36, bg: color, corner: 70)
    }

    func refresh() {
        let t = "Хост ПК: \(Prefs.host)\nUDP \(Prefs.udpPort) · TCP \(Prefs.tcpPort) · IPD 0.064 м\n\(world.handStatus())"
        info.geometry?.firstMaterial?.diffuse.contents = UI.label(
            t, size: CGSize(width: 1200, height: 400), font: 36, bg: UIColor(white: 0.1, alpha: 0.9))
        let on = world.passthroughOn
        passBtn?.setImage(SettingsWindow.button(on ? "Камера на фоне: ВКЛ" : "Камера на фоне: ВЫКЛ",
                                                color: on ? UIColor(red: 0.1, green: 0.5, blue: 0.3, alpha: 0.96)
                                                          : UIColor(white: 0.22, alpha: 0.96)))
        let names = ["Размер камеры: реальный", "Размер камеры: средний", "Размер камеры: на весь экран"]
        sizeBtn?.setImage(SettingsWindow.button(names[Prefs.camMode % 3]))
    }
}

private extension ButtonNode {
    @discardableResult
    func also(_ f: (ButtonNode) -> Void) -> ButtonNode { f(self); return self }
}
