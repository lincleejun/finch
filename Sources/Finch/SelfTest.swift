import AppKit
import FinchCore
import SwiftUI

/// End-to-end check that drives the real coordinator and the real menu builder.
/// It changes the desktop wallpaper, so run it against a scratch FINCH_HOME:
///   FINCH_HOME=/tmp/finch-test FINCH_SELFTEST=1 FINCH_DEBUG=1 .build/debug/Finch
/// The state file there must already list at least one folder with two or more landscape photos.
@MainActor
enum SelfTest {
    static func run(_ c: Coordinator, _ menu: MenuController, settings: NSView) {
        Task {
            func settle() async { try? await Task.sleep(for: .seconds(2)) }
            func check(_ ok: Bool, _ what: String) {
                print((ok ? "ok   " : "FAIL ") + what)
                if !ok { exit(1) }
            }
            func onScreen() -> String? { NSScreen.main.flatMap { NSWorkspace.shared.desktopImageURL(for: $0)?.path } }

            for _ in 0..<15 where c.state.current == nil { await settle() }
            check(c.state.current != nil, "a photo is shown after the first scan")
            check(onScreen() == c.currentURL?.path, "the system wallpaper is Finch's local copy")

            let first = c.state.current
            c.next(); await settle()
            check(c.state.current != first, "next shows a different photo")
            check(onScreen() == c.currentURL?.path, "the system wallpaper follows")
            let second = c.state.current
            c.previous(); await settle()
            check(c.state.current == first, "previous goes back")
            c.next(); await settle()
            check(c.state.current == second, "next after previous walks forward through history")

            c.toggleStar()
            check(c.state.isStarred(second!), "star marks the current photo")
            c.solo(nil)
            check(c.pool == [second!], "\"use only Starred\" narrows the pool to the starred photo")
            check(c.state.current == second, "changing sources does not replace the photo on screen")
            let id = c.state.sources[0].id
            c.remove(id)
            check(c.state.isStarred(second!), "stars survive removing the source")
            c.addFolders([URL(fileURLWithPath: ProcessInfo.processInfo.environment["FINCH_SELFTEST_FOLDER"] ?? "/nonexistent")])
            await settle()
            c.solo(c.state.sources.first?.id)

            c.togglePause()
            check(c.state.paused && c.nextFire == nil, "pause stops the timer")
            c.next(); await settle()
            check(c.state.current != second, "next still works while paused")
            c.togglePause()
            let wait = c.nextFire?.timeIntervalSinceNow ?? 0
            check(abs(wait - c.state.interval) < 2, "resume starts one full interval")
            c.toggleStar(); c.toggleStar()
            c.state.starredEnabled = true

            c.state.hotkeys["next"] = Hotkey(keyCode: 124, modifiers: (1 << 18) | (1 << 19) | (1 << 17), key: "\u{F703}")
            check(c.hotkeyConflicts.isEmpty, "a global shortcut registers")
            c.addFolders([URL(fileURLWithPath: "/nonexistent-finch-test")]); await settle()
            check(c.status[c.state.sources.last!.id] == .offline, "a missing folder is marked offline, others keep working")
            check(Store(url: URL(fileURLWithPath: ProcessInfo.processInfo.environment["FINCH_HOME"]!).appendingPathComponent("state.json")).load() == c.state,
                  "state on disk matches memory")

            let m = NSMenu()
            menu.menuNeedsUpdate(m)
            print("--- menu")
            dump(m, indent: "")
            snapshot(m.items.first?.view, to: "header.png")
            snapshot(settings, to: "settings.png")
            print("self-test passed")
            exit(0)
        }
    }

    private static func dump(_ menu: NSMenu, indent: String) {
        for item in menu.items {
            if item.isSeparatorItem { print(indent + "────"); continue }
            if let view = item.view {
                let text = view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
                print(indent + "[header] " + text.joined(separator: " | "))
                continue
            }
            let mark = item.state == .on ? "✓ " : "  "
            let badge = item.badge.map { "  (\($0.itemCount))" } ?? ""
            print(indent + mark + item.title + badge + (item.isEnabled ? "" : "  [disabled]"))
            if let sub = item.submenu { dump(sub, indent: indent + "      ") }
        }
    }

    private static func snapshot(_ view: NSView?, to name: String) {
        guard let view, let home = ProcessInfo.processInfo.environment["FINCH_HOME"] else { return }
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView?.addSubview(view)
        window.contentView?.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: home).appendingPathComponent(name))
    }
}
