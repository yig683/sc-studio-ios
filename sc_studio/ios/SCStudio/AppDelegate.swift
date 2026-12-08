import UIKit
import AVFoundation

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            NSLog("AVAudioSession setup warning: %@", error.localizedDescription)
        }

        let win = UIWindow(frame: UIScreen.main.bounds)
        win.backgroundColor = UIColor(red: 0x0d / 255.0, green: 0x0d / 255.0, blue: 0x10 / 255.0, alpha: 1.0)
        win.rootViewController = MainViewController()
        win.makeKeyAndVisible()
        window = win
        return true
    }
}
