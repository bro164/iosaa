import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UIApplication.shared.isIdleTimerDisabled = true
        // Внутри LiveContainer сцена уже создана хостом — цепляем окно к ней, иначе экран останется чёрным.
        let w: UIWindow
        if let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene {
            w = UIWindow(windowScene: scene)
        } else {
            w = UIWindow(frame: UIScreen.main.bounds)
        }
        w.rootViewController = VRViewController()
        w.makeKeyAndVisible()
        window = w
        return true
    }
}
