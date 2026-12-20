import UIKit
import SceneKit
import CoreImage
import simd

final class VRViewController: UIViewController {
    private let world = World()
    private let headTracker = HeadTracker()
    private let hands = HandTracker()
    private let client = SteamVRClient()
    private lazy var router = InputRouter(world: world)
    private lazy var visual = HandsVisual(parent: world.head)

    private let leftView = SCNView()
    private let rightView = SCNView()
    private let leftImg = UIView()
    private let rightImg = UIView()
    private let leftMsg = UILabel()
    private let rightMsg = UILabel()

    private var link: CADisplayLink?
    private let lock = NSLock()
    private var handsFrame = HandsFrame()
    private var handsStamp = CACurrentMediaTime()
    private var shared = TrackingSnapshot()
    private var streaming = false
    private var lastTick = CACurrentMediaTime()
    private var smoothRot: [simd_quatf?] = [nil, nil]
    private var lastGood: [HandState?] = [nil, nil]
    private var lastGoodTime: [Double] = [0, 0]
    private var jointFilters: [[OneEuro3]] = (0..<2).map { _ in
        (0..<21).map { _ in OneEuro3(minCutoff: 1.4, beta: 10, depthCutoff: 0.6) }
    }
    private var prevY: [Float?] = [nil, nil]
    private var swing: Float = 0
    private let ciContext = CIContext()
    private var lastCam = CACurrentMediaTime()

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var shouldAutorotate: Bool { false }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let eyes: [(SCNView, SCNNode)] = [(leftView, world.leftEye), (rightView, world.rightEye)]
        for (v, eye) in eyes {
            v.scene = world.scene
            v.pointOfView = eye
            v.antialiasingMode = .multisampling2X
            v.preferredFramesPerSecond = 60
            v.rendersContinuously = true
            v.isPlaying = true
            v.backgroundColor = .black
            view.addSubview(v)
        }

        let halves: [(UIView, UILabel, CGFloat)] = [(leftImg, leftMsg, 0), (rightImg, rightMsg, 0.5)]
        for (v, label, x) in halves {
            v.backgroundColor = .black
            v.layer.contentsGravity = .resizeAspectFill
            v.layer.contentsRect = CGRect(x: x, y: 0, width: 0.5, height: 1)
            v.layer.magnificationFilter = .linear
            v.clipsToBounds = true
            v.isHidden = true
            label.textColor = .white
            label.textAlignment = .center
            label.numberOfLines = 0
            label.font = .systemFont(ofSize: 18, weight: .semibold)
            label.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: v.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                label.widthAnchor.constraint(lessThanOrEqualTo: v.widthAnchor, multiplier: 0.9)])
            view.addSubview(v)
        }

        let exit = UILongPressGestureRecognizer(target: self, action: #selector(emergencyExit(_:)))
        exit.numberOfTouchesRequired = 2
        exit.minimumPressDuration = 1.2
        view.addGestureRecognizer(exit)

        world.webHost = view
        world.onConnect = { [weak self] in self?.connect() }
        world.onRecenter = { [weak self] in self?.headTracker.recenter() }
        world.handStatus = { [weak self] in
            guard let s = self else { return "" }
            return s.hands.status + "\nОК-знак = клик · кулак = хват · махи руками = ходьба"
        }

        hands.onFrame = { [weak self] f in
            guard let s = self else { return }
            s.lock.lock()
            s.handsFrame = f
            s.handsStamp = CACurrentMediaTime()
            s.lock.unlock()
        }
        // Камера 1x на фон (до 30 кадров/с, 960 px по ширине)
        hands.onPixelBuffer = { [weak self] pb in
            guard let s = self, s.world.passthroughOn else { return }
            let now = CACurrentMediaTime()
            guard now - s.lastCam > 1.0 / 30 else { return }
            s.lastCam = now
            let ci = CIImage(cvPixelBuffer: pb)
            let k = 960 / ci.extent.width
            let scaled = ci.transformed(by: CGAffineTransform(scaleX: k, y: k))
            guard let cg = s.ciContext.createCGImage(scaled, from: scaled.extent) else { return }
            let aspect = Float(ci.extent.width / ci.extent.height)
            let tanH = s.hands.fovTan
            DispatchQueue.main.async { s.world.updateCamera(cg, tanH: tanH, aspect: aspect) }
        }
        client.snapshot = { [weak self] in
            guard let s = self else { return TrackingSnapshot() }
            s.lock.lock(); defer { s.lock.unlock() }
            return s.shared
        }
        client.onFrame = { [weak self] img in self?.show(img) }
        client.onClosed = { [weak self] reason in self?.disconnected(reason) }

        _ = visual
        headTracker.start()
        hands.start()

        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFramesPerSecond = 60
        l.add(to: .main, forMode: .common)
        link = l
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let scene = view.window?.windowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
        setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width / 2, h = view.bounds.height
        leftView.frame = CGRect(x: 0, y: 0, width: w, height: h)
        rightView.frame = CGRect(x: w, y: 0, width: w, height: h)
        leftImg.frame = leftView.frame
        rightImg.frame = rightView.frame
    }

    // MARK: подключение к ПК

    private func connect() {
        guard !streaming else { return }
        streaming = true
        router.reset()
        leftView.isHidden = true; rightView.isHidden = true
        leftView.isPlaying = false; rightView.isPlaying = false
        leftImg.isHidden = false; rightImg.isHidden = false
        leftImg.layer.contents = nil; rightImg.layer.contents = nil
        let msg = "Подключение к \(Prefs.host)…\n(выход: удерживайте два пальца на экране)"
        leftMsg.text = msg; rightMsg.text = msg
        leftMsg.isHidden = false; rightMsg.isHidden = false
        client.connect(host: Prefs.host)
    }

    private func show(_ img: CGImage) {
        guard streaming else { return }
        leftMsg.isHidden = true; rightMsg.isHidden = true
        leftImg.layer.contents = img
        rightImg.layer.contents = img
    }

    private func disconnected(_ reason: String) {
        guard streaming else { return }
        streaming = false
        leftImg.isHidden = true; rightImg.isHidden = true
        leftView.isHidden = false; rightView.isHidden = false
        leftView.isPlaying = true; rightView.isPlaying = true
        world.showToast(reason)
    }

    @objc private func emergencyExit(_ g: UILongPressGestureRecognizer) {
        if g.state == .began && streaming { client.disconnect("Отключено вручную (два пальца)") }
    }

    // MARK: главный цикл

    @objc private func tick() {
        let now = CACurrentMediaTime()
        let dt = Float(min(max(now - lastTick, 0.001), 0.1))
        lastTick = now

        let q = headTracker.orientation
        world.head.simdOrientation = q

        lock.lock()
        let frame = handsFrame
        let age = now - handsStamp
        lock.unlock()

        var states = [frame.left, frame.right]
        if age > 0.3 { states[0].tracked = false; states[1].tracked = false }
        for i in 0..<2 {
            if states[i].tracked {
                var st = states[i]
                for k in 0..<21 { st.joints[k] = jointFilters[i][k].filter(st.joints[k], at: now) }
                st.position = (st.joints[0] + st.joints[9]) * 0.5
                if let old = smoothRot[i] {
                    let ang = 2 * acos(min(1, abs(simd_dot(old, st.rotation))))
                    st.rotation = simd_slerp(old, st.rotation, min(0.9, 0.25 + ang * 1.2))
                }
                smoothRot[i] = st.rotation
                lastGood[i] = st
                lastGoodTime[i] = now
                states[i] = st
            } else if let g = lastGood[i], now - lastGoodTime[i] < 0.2 {
                states[i] = g                    // короткие пропадания Vision не рвут руку
            } else {
                lastGood[i] = nil
                smoothRot[i] = nil
                for k in 0..<21 { jointFilters[i][k].reset() }
            }
        }
        visual.update(states)

        let origin = SIMD3<Float>(0, World.eyeHeight, 0)
        var snap = TrackingSnapshot()
        snap.head = q
        func conv(_ s: HandState) -> HandWorld {
            HandWorld(tracked: s.tracked, position: origin + q.act(s.position),
                      rotation: (q * s.rotation).normalized, trigger: s.trigger, grip: s.grip,
                      triggerButton: s.pinching, gripButton: s.fist)
        }
        snap.left = conv(states[0])
        snap.right = conv(states[1])
        snap.move = SIMD2<Float>(0, walk(snap, dt: dt))
        lock.lock(); shared = snap; lock.unlock()

        guard !streaming else { return }

        let worlds = [snap.left, snap.right]
        for i in 0..<2 {
            if worlds[i].tracked {
                let o = worlds[i].position
                let d = simd_normalize(o - origin)
                router.update(i, origin: o, dir: d, down: states[i].pinching)
            } else {
                router.update(i, origin: nil, dir: nil, down: false)
            }
        }
    }

    /// Ходьба «на месте»: обе руки качаются вверх-вниз (как при ходьбе) → движение вперёд.
    private func walk(_ s: TrackingSnapshot, dt: Float) -> Float {
        var e: Float = 0
        var both = true
        for (i, h) in [s.left, s.right].enumerated() {
            if h.tracked {
                let y = h.position.y
                if let p = prevY[i] { e += abs(y - p) / dt }
                prevY[i] = y
            } else {
                prevY[i] = nil
                both = false
            }
        }
        swing += ((both ? e : 0) - swing) * min(1, dt * 6)
        return min(max((swing - 0.35) / 0.8, 0), 1)
    }
}
