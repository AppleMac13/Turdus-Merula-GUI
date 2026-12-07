import Cocoa
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private let deviceDetector = DeviceDetector()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let contentSize = NSSize(width: 480, height: 384)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )

        window.title = "Turdus Merula GUI"
        window.contentMinSize = contentSize
        window.contentMaxSize = contentSize
        window.contentViewController = NSHostingController(
            rootView: ContentView(deviceDetector: deviceDetector)
        )
        window.setContentSize(contentSize)
        window.center()
        window.makeKeyAndOrderFront(nil)

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
