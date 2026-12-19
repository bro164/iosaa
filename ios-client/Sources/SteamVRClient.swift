import Foundation
import Network
import ImageIO
import UIKit

/// UDP: трекинг (60 Гц) → ПК. TCP: кадры SBS-JPEG ← ПК (4 байта длины big-endian + JPEG, длина 0 = «ПК остановлен»).
final class SteamVRClient {
    var snapshot: (() -> TrackingSnapshot)?
    var onFrame: ((CGImage) -> Void)?
    var onClosed: ((String) -> Void)?

    private let q = DispatchQueue(label: "quest.net", qos: .userInteractive)
    private let decodeQ = DispatchQueue(label: "quest.decode", qos: .userInteractive)
    private var udp: NWConnection?
    private var tcp: NWConnection?
    private var timer: DispatchSourceTimer?
    private var buffer = Data()
    private var seq: UInt32 = 0
    private var active = false
    private var decoding = false
    private var lastRx = Date()

    func connect(host: String) {
        q.async {
            self.teardown()
            self.active = true
            self.lastRx = Date()
            guard let up = NWEndpoint.Port(rawValue: Prefs.udpPort),
                  let tpPort = NWEndpoint.Port(rawValue: Prefs.tcpPort) else { return }
            let h = NWEndpoint.Host(host)

            let u = NWConnection(host: h, port: up, using: .udp)
            u.start(queue: self.q)
            self.udp = u

            let params = NWParameters.tcp
            if let o = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                o.noDelay = true
                o.connectionTimeout = 6
            }
            let t = NWConnection(host: h, port: tpPort, using: params)
            t.stateUpdateHandler = { [weak self, weak t] state in
                guard let self = self, self.active, t === self.tcp else { return }
                switch state {
                case .ready: self.startStreaming()
                case .failed(let e): self.finish("Ошибка соединения: \(e.localizedDescription)")
                case .waiting(let e): self.finish("ПК недоступен (\(e.localizedDescription)). Проверьте IP и брандмауэр.")
                default: break
                }
            }
            self.tcp = t
            t.start(queue: self.q)
        }
    }

    func disconnect(_ reason: String) { q.async { self.finish(reason) } }

    private func startStreaming() {
        receive()
        let tm = DispatchSource.makeTimerSource(queue: q)
        tm.schedule(deadline: .now(), repeating: .microseconds(16_667), leeway: .milliseconds(1))
        tm.setEventHandler { [weak self] in self?.tick() }
        tm.resume()
        timer = tm
    }

    private func tick() {
        guard active, let s = snapshot?() else { return }
        seq &+= 1
        udp?.send(content: Packet.encode(seq: seq, s), completion: .contentProcessed({ _ in }))
        if Date().timeIntervalSince(lastRx) > 10 { finish("Нет видео от ПК (10 с)") }
    }

    private func receive() {
        tcp?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [weak self] data, _, complete, error in
            guard let self = self, self.active else { return }
            if let d = data, !d.isEmpty {
                self.lastRx = Date()
                self.buffer.append(d)
                if !self.drain() { return }
            }
            if complete || error != nil { self.finish("Соединение с ПК закрыто"); return }
            self.receive()
        }
    }

    private func drain() -> Bool {
        var latest: Data?
        while buffer.count >= 4 {
            let s = buffer.startIndex
            let len = Int(buffer[s]) << 24 | Int(buffer[s + 1]) << 16 | Int(buffer[s + 2]) << 8 | Int(buffer[s + 3])
            if len == 0 { finish("ПК остановил SteamVR / сервер"); return false }
            if len > 16_000_000 { finish("Ошибка протокола"); return false }
            if buffer.count < 4 + len { break }
            latest = buffer.subdata(in: (s + 4)..<(s + 4 + len))
            buffer.removeFirst(4 + len)
        }
        if let l = latest { decode(l) }
        return true
    }

    private func decode(_ d: Data) {
        guard !decoding else { return }
        decoding = true
        decodeQ.async { [weak self] in
            var img: CGImage?
            let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            if let src = CGImageSourceCreateWithData(d as CFData, nil) {
                img = CGImageSourceCreateImageAtIndex(src, 0, opts)
            }
            self?.q.async { self?.decoding = false }
            if let i = img { DispatchQueue.main.async { self?.onFrame?(i) } }
        }
    }

    private func finish(_ reason: String) {
        guard active else { return }
        teardown()
        DispatchQueue.main.async { self.onClosed?(reason) }
    }

    private func teardown() {
        active = false
        timer?.cancel(); timer = nil
        tcp?.cancel(); udp?.cancel()
        tcp = nil; udp = nil
        buffer.removeAll()
        decoding = false
    }
}
