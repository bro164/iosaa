import Foundation

struct CustomApp: Codable, Equatable {
    var name: String
    var url: String
}

enum Prefs {
    private static let d = UserDefaults.standard
    static let udpPort: UInt16 = 9943
    static let tcpPort: UInt16 = 9944

    static var host: String {
        get { d.string(forKey: "host") ?? "192.168.0.100" }
        set { d.set(newValue, forKey: "host") }
    }

    static var passthrough: Bool {
        get { d.object(forKey: "passthrough") as? Bool ?? true }
        set { d.set(newValue, forKey: "passthrough") }
    }

    /// 0 — реальный угол камеры, 1 — средний, 2 — во весь экран (по умолчанию)
    static var camMode: Int {
        get { d.object(forKey: "camMode") as? Int ?? 2 }
        set { d.set(newValue, forKey: "camMode") }
    }

    static var apps: [CustomApp] {
        get {
            guard let data = d.data(forKey: "apps"),
                  let a = try? JSONDecoder().decode([CustomApp].self, from: data) else { return [] }
            return a
        }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "apps") }
    }
}
