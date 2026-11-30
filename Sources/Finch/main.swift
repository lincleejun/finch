import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let coordinator = Coordinator()
    private var menu: MenuController?
    private var settings: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = MenuController(coordinator) { [weak self] in self?.openSettings() }
        self.menu = menu
        coordinator.onChange = { [weak menu] in menu?.refreshIcon() }
        coordinator.onStarHotkey = { [weak menu] in menu?.flashStar() }
        NSApp.servicesProvider = menu
        coordinator.start()
        if ProcessInfo.processInfo.environment["FINCH_SELFTEST"] != nil {
            let view = NSHostingView(rootView: SettingsView(c: coordinator))
            view.frame = NSRect(x: 0, y: 0, width: 580, height: 460)
            SelfTest.run(coordinator, menu, settings: view)
        }
    }

    /// A folder dropped on the app icon, or `open -a Finch <folder>`.
    func application(_ application: NSApplication, open urls: [URL]) { coordinator.open(urls) }

    private func openSettings() {
        if settings == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(c: coordinator)))
            window.title = L("Finch Settings", "Finch 设置")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }
}

MainActor.assumeIsolated {
    // Two instances would fight over the wallpaper and overwrite each other's state. FINCH_HOME runs
    // (tests, development) have their own state and may run side by side.
    if ProcessInfo.processInfo.environment["FINCH_HOME"] == nil, let id = Bundle.main.bundleIdentifier,
       NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
        log("another Finch is already running")
        exit(0)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
