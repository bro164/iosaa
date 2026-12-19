import Foundation
import simd

struct HandWorld {
    var tracked = false
    var position = SIMD3<Float>(0, 0, 0)
    var rotation = PoseMath.identity
    var trigger: Float = 0
    var grip: Float = 0
    var triggerButton = false
    var gripButton = false
}

struct TrackingSnapshot {
    var head = PoseMath.identity
    var move = SIMD2<Float>(0, 0)         // «ходьба» взмахами рук: x — вбок, y — вперёд (-1…1)
    var left = HandWorld()
    var right = HandWorld()
}

/// Бинарный пакет «QVR2» (little-endian), 106 байт, 60 раз в секунду по UDP:
/// magic[4] seq:u32 head_quat(x,y,z,w):4f move(x,y):2f  + 2 × рука
/// рука: flags:u8 (1=tracked 2=trigger 4=grip) pos:3f quat:4f trigger:f grip:f
enum Packet {
    static func encode(seq: UInt32, _ s: TrackingSnapshot) -> Data {
        var d = Data(capacity: 106)
        d.append(contentsOf: [0x51, 0x56, 0x52, 0x32])
        d.put(seq)
        d.put(s.head)
        d.put(s.move.x); d.put(s.move.y)
        for h in [s.left, s.right] {
            var flags: UInt8 = 0
            if h.tracked { flags |= 1 }
            if h.triggerButton { flags |= 2 }
            if h.gripButton { flags |= 4 }
            d.append(flags)
            d.put(h.position); d.put(h.rotation); d.put(h.trigger); d.put(h.grip)
        }
        return d
    }
}

private extension Data {
    mutating func put(_ v: UInt32) {
        var x = v.littleEndian
        Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) }
    }
    mutating func put(_ v: Float) { put(v.bitPattern) }
    mutating func put(_ v: SIMD3<Float>) { put(v.x); put(v.y); put(v.z) }
    mutating func put(_ q: simd_quatf) { put(q.imag.x); put(q.imag.y); put(q.imag.z); put(q.real) }
}
