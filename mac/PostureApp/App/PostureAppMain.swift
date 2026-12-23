import SwiftUI
import os

@main
struct PostureAppMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("Posture App", systemImage: "figure.walk") {
            MenuBarMenu(app: appDelegate.app, account: appDelegate.account)
        }
        Window("Stats", id: StatsView.windowID) {
            StatsView { appDelegate.app.stats(days: $0) }
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        Window("Cadence", id: SignInView.windowID) {
            SignInView(account: appDelegate.account)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        Window("Camera test", id: CameraTestView.windowID) {
            CameraTestView(model: appDelegate.cameraTest)
        }
        .windowResizability(.contentSize)
        // Only from the menu: never open by itself and turn the camera on.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    private let notifier = CameraNotifier()
    private let presence = PresenceMonitor()
    private let cameras = CameraFinder()
    private lazy var store = Self.openStore()

    /// Tests launch the app too, and mustn't read the Keychain.
    private(set) lazy var account = CadenceAccount(
        server: CadenceAccount.server(from: .standard), web: Web(), vault: Self.isTesting ? MemoryVault() : KeychainVault()
    )
    private(set) lazy var app = AppController(
        presence: presence,
        microphone: MicrophoneUse(),
        cameras: cameras,
        notifier: notifier,
        watch: CameraWatch(),
        island: IslandController(),
        walkBreak: WalkBreakController(),
        agenda: account,
        store: store
    )
    private(set) lazy var cameraTest = {
        let model = CameraTestModel(cameras: cameras, presence: presence, store: store)
        model.onOpenChange = { [weak self] in self?.app.isCameraTestOpen = $0 }
        return model
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isTesting else { return }
        notifier.activate()
        app.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !Self.isTesting else { return }
        app.stop()
    }

    /// The walk timer still works if the log can't be opened.
    private static func openStore() -> LogStore? {
        do { return try LogStore(folder: isTesting ? nil : LogStore.defaultFolder) } catch {
            Log.store.error("log unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
