import AVFoundation
import Vision
import simd

struct HandState {
    var tracked = false
    var position = SIMD3<Float>(0, 0, -0.4)          // метры, система координат головы
    var rotation = PoseMath.identity
    var trigger: Float = 0
    var grip: Float = 0
    var pinching = false                              // ОК-знак (кольцо из большого и указательного)
    var fist = false
    var joints = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, -0.4), count: 21)
}

struct HandsFrame {
    var left = HandState()
    var right = HandState()
}

enum HandSkeleton {
    static let joints: [VNHumanHandPoseObservation.JointName] = [
        .wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip]
    static let bones: [(Int, Int)] = [
        (0, 1), (1, 2), (2, 3), (3, 4),
        (0, 5), (5, 6), (6, 7), (7, 8),
        (0, 9), (9, 10), (10, 11), (11, 12),
        (0, 13), (13, 14), (14, 15), (15, 16),
        (0, 17), (17, 18), (18, 19), (19, 20),
        (5, 9), (9, 13), (13, 17)]
    static let indexTip = 8
}

final class HandTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onFrame: ((HandsFrame) -> Void)?
    var onPixelBuffer: ((CVPixelBuffer) -> Void)?
    var fovTan: Float { tanH }
    private(set) var status = "камера не запущена"

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "quest.hands", qos: .userInteractive)
    private let request: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()
    private var tanH: Float = 0.68
    private var cameraName = ""
    private var pinchOn = [false, false]
    private var fistOn = [false, false]
    private var prevTracked = [false, false]
    private var prevPos = [SIMD3<Float>.zero, SIMD3<Float>.zero]
    private var smPinch: [Float] = [1, 1]
    private var smCurl: [Float] = [1.8, 1.8]

    private struct Raw {
        var state: HandState
        var imgX: Float
        var pinchRatio: Float
        var curl: Float
    }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            queue.async { self.configure() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.queue.async { self.configure() } } else { self.status = "нет доступа к камере" }
            }
        default:
            status = "нет доступа к камере (Настройки iOS → Quest VR)"
        }
    }

    private func configure() {
        // Только основная камера 1x: сверхширокую (0.5x) закрывает корпус шлема.
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else {
            status = "камера недоступна"
            return
        }
        cameraName = "основная 1x"

        session.beginConfiguration()
        if session.canAddInput(input) { session.addInput(input) }
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(out) { session.addOutput(out) }
        session.commitConfiguration()

        var fps: Int32 = 30
        do {
            try device.lockForConfiguration()
            var chosen: AVCaptureDevice.Format?
            for f in device.formats {
                let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                guard d.width == 1280, d.height == 720 else { continue }
                if f.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= 60 }) {
                    chosen = f; fps = 60; break
                }
                if chosen == nil { chosen = f }
            }
            if let c = chosen {
                device.activeFormat = c
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: fps)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: fps)
            }
            device.unlockForConfiguration()
        } catch {}
        tanH = tan(device.activeFormat.videoFieldOfView * Float.pi / 360)
        session.startRunning()
        status = "камера: \(cameraName), \(fps) fps"
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onPixelBuffer?(pb)
        // Буфер задней камеры в ландшафте (LandscapeRight) уже «вертикален» — поворот не нужен.
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up, options: [:])
        try? handler.perform([request])
        let w = Float(CVPixelBufferGetWidth(pb)), h = Float(CVPixelBufferGetHeight(pb))
        let raws = (request.results ?? []).compactMap { measure($0, w: w, h: h) }

        var left: Raw?, right: Raw?
        if raws.count >= 2 {
            let s = raws.sorted { $0.imgX < $1.imgX }
            left = s.first; right = s.last
        } else if let r = raws.first {
            let p = r.state.position
            if prevTracked[0] || prevTracked[1] {
                let dl = prevTracked[0] ? simd_length(prevPos[0] - p) : Float.greatestFiniteMagnitude
                let dr = prevTracked[1] ? simd_length(prevPos[1] - p) : Float.greatestFiniteMagnitude
                if dl <= dr { left = r } else { right = r }
            } else if r.imgX < 0.5 { left = r } else { right = r }
        }
        let frame = HandsFrame(left: finalize(left, 0), right: finalize(right, 1))
        status = "камера: \(cameraName) · рук: \(raws.count)"
        onFrame?(frame)
    }

    private func measure(_ obs: VNHumanHandPoseObservation, w: Float, h: Float) -> Raw? {
        guard let pts = try? obs.recognizedPoints(.all),
              let wr = pts[.wrist], wr.confidence > 0.3 else { return nil }
        let wrist = SIMD2<Float>(Float(wr.location.x), Float(wr.location.y))
        var p = [SIMD2<Float>](repeating: wrist, count: 21)
        for (i, name) in HandSkeleton.joints.enumerated() {
            if let q = pts[name], q.confidence > 0.2 {
                p[i] = SIMD2<Float>(Float(q.location.x), Float(q.location.y))
            }
        }
        func px(_ a: SIMD2<Float>) -> SIMD2<Float> { SIMD2<Float>(a.x * w, a.y * h) }
        let palmPx = simd_length(px(p[9]) - px(p[0]))
        guard palmPx > 8 else { return nil }

        // Глубина по размеру ладони (запястье → основание среднего пальца ≈ 9.5 см).
        var d = 0.095 / ((palmPx / w) * 2 * tanH)
        let widthPx = simd_length(px(p[5]) - px(p[17]))            // ширина ладони (≈ 7.5 см)
        if widthPx > 8 { d = min(d, 0.075 / ((widthPx / w) * 2 * tanH)) }   // меньше ошибка при наклоне кисти
        d = min(max(d, 0.15), 0.9)
        let tanV = tanH * h / w
        var joints = [SIMD3<Float>](repeating: .zero, count: 21)
        for i in 0..<21 {
            joints[i] = SIMD3<Float>((p[i].x - 0.5) * 2 * tanH * d, (p[i].y - 0.5) * 2 * tanV * d, -d)
        }
        let pinchRatio = simd_length(px(p[4]) - px(p[8])) / palmPx
        let curl = (simd_length(px(p[12]) - px(p[0])) + simd_length(px(p[16]) - px(p[0]))
                    + simd_length(px(p[20]) - px(p[0]))) / 3 / palmPx
        let v = px(p[9]) - px(p[0])
        let roll = atan2(v.x, v.y)                      // поворот кисти вокруг оси «вперёд»

        var s = HandState()
        s.tracked = true
        s.joints = joints
        s.position = (joints[0] + joints[9]) * 0.5
        let aim = PoseMath.lookRotation(forward: simd_normalize(s.position))
        s.rotation = (aim * simd_quatf(angle: roll, axis: SIMD3<Float>(0, 0, -1))).normalized
        return Raw(state: s, imgX: (p[0].x + p[9].x) / 2, pinchRatio: pinchRatio, curl: curl)
    }

    private func finalize(_ r: Raw?, _ i: Int) -> HandState {
        guard let r = r else {
            pinchOn[i] = false; fistOn[i] = false; prevTracked[i] = false
            return HandState()
        }
        var s = r.state
        let pr = prevTracked[i] ? smPinch[i] * 0.4 + r.pinchRatio * 0.6 : r.pinchRatio
        let cu = prevTracked[i] ? smCurl[i] * 0.4 + r.curl * 0.6 : r.curl
        smPinch[i] = pr
        smCurl[i] = cu
        fistOn[i] = fistOn[i] ? cu < 1.5 : cu < 1.2
        let extended = cu > 1.35                        // остальные пальцы выпрямлены → это ОК-знак, а не кулак
        let ring = pinchOn[i] ? pr < 0.45 : pr < 0.30
        pinchOn[i] = ring && extended && !fistOn[i]
        s.fist = fistOn[i]
        s.pinching = pinchOn[i]
        s.trigger = pinchOn[i] ? 1 : (extended ? min(max((0.6 - pr) / 0.35, 0), 0.9) : 0)
        s.grip = fistOn[i] ? 1 : min(max((1.7 - cu) / 0.6, 0), 0.9)
        prevTracked[i] = true
        prevPos[i] = s.position
        return s
    }
}
