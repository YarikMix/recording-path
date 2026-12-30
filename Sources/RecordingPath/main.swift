import AppKit
import RecordingCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let startup = AppStartup()
    private var launch: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        launch = Task { await startup.start() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !startup.isWatching {
            launch = Task { await startup.start() }
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        launch?.cancel()
        startup.stop()
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
