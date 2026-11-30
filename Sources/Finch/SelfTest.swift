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
            for _ in 0..<5 where c.state.current == first { await settle() }   // a sleeping disk takes a while to copy from
            check(c.state.current != first, "next shows a different photo")
            check(onScreen() == c.currentURL?.path, "the system wallpaper follows")
            let second = c.state.current
            c.previous(); await settle()
            check(c.state.current == first, "previous goes back")
            c.next(); await settle()
            check(c.state.current == second, "next after previous walks forward through history")

            c.toggleStar()
            check(c.state.isStarred(second!), "star marks the current photo")
            c.toggleStarredOnly()
            check(c.pool == [second!], "\"Starred Only\" narrows the pool to the starred photo")
            check(c.state.current == second, "changing the filter does not replace the photo on screen")
            let id = c.state.sources[0].id
            c.remove(id)
            check(c.state.isStarred(second!) && c.pool.isEmpty, "stars survive removing the source, but are no longer shown")
            c.toggleStarredOnly()
            c.addFolders([URL(fileURLWithPath: ProcessInfo.processInfo.environment["FINCH_SELFTEST_FOLDER"] ?? "/nonexistent")])
            await settle()
            c.solo(c.state.sources[0].id)

            c.togglePause()
            check(c.state.paused && c.nextFire == nil, "pause stops the timer")
            c.next(); await settle()
            check(c.state.current != second, "next still works while paused")
            c.togglePause()
            let wait = c.nextFire?.timeIntervalSinceNow ?? 0
            check(abs(wait - c.state.interval) < 2, "resume starts one full interval")
            c.toggleStar(); c.toggleStar()

            c.state.hotkeys["next"] = Hotkey(keyCode: 124, modifiers: (1 << 18) | (1 << 19) | (1 << 17), key: "\u{F703}")
            check(c.hotkeyConflicts.isEmpty, "a global shortcut registers")
            c.addFolders([URL(fileURLWithPath: "/nonexistent-finch-test")]); await settle()
            check(c.status[c.state.sources.last!.id] == .offline, "a missing folder is marked offline, others keep working")
            check(Store(url: URL(fileURLWithPath: ProcessInfo.processInfo.environment["FINCH_HOME"]!).appendingPathComponent("state.json")).load() == c.state,
                  "state on disk matches memory")

            let fm = FileManager.default
            let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FINCH_HOME"]!)
            let store = Store(url: home.appendingPathComponent("state.json"))
            let main = c.state.sources[0].id
            @MainActor func source(_ dir: URL) -> UUID { c.state.sources.first { $0.path == dir.path }!.id }
            @MainActor func header(_ m: NSMenu) -> String {
                (m.items.first?.view?.subviews ?? []).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " | ")
            }

            c.solo(main); c.enableAll()
            check(c.state.sources.allSatisfy(\.enabled), "\"All Sources\" restores everything after \"Use Only\"")
            check(c.setHotkey("star", c.state.hotkeys["next"]!) == "next" && c.state.hotkeys["star"] == nil,
                  "a shortcut already used by another Finch action is rejected and that action is named")

            // A second folder with one photo, to untick, edit and move.
            let extra = home.appendingPathComponent("extra"), x = extra.appendingPathComponent("x.jpg")
            try? fm.removeItem(at: extra)
            try! fm.createDirectory(at: extra, withIntermediateDirectories: true)
            try! fm.copyItem(atPath: c.state.current!.id, toPath: x.path)
            c.addFolders([extra]); await settle()
            c.solo(source(extra)); c.next(); await settle()
            check(c.state.current == .file(x.path), "a newly added folder is used")
            let copy = c.currentURL!
            let edited = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 3600).rounded(.down))
            try! fm.setAttributes([.modificationDate: edited], ofItemAtPath: x.path)
            c.next(); await settle()
            check(c.state.current == .file(x.path) && c.currentURL != copy && !fm.fileExists(atPath: copy.path),
                  "a photo edited in place gets a fresh local copy, and the old copy is pruned")
            let copy2 = c.currentURL!
            try! fm.setAttributes([.modificationDate: edited.addingTimeInterval(0.25)], ofItemAtPath: x.path)
            c.next(); await settle()
            check(c.currentURL != copy2, "…also when it is edited again within the same second")
            let copy3 = c.currentURL!
            let handle = try! FileHandle(forWritingTo: x)
            handle.seekToEndOfFile(); handle.write(Data(count: 16)); try! handle.close()
            try! fm.setAttributes([.modificationDate: edited.addingTimeInterval(0.25)], ofItemAtPath: x.path)
            c.next(); await settle()
            check(c.currentURL != copy3, "…or keeps its time but changes size")
            c.toggleStar()
            for _ in 0..<4 { c.previous(); await settle() }   // x is in the history four times by now
            check(c.state.current != .file(x.path), "previous leaves the second folder's photo")
            c.solo(main); c.next(); await settle()
            check(c.state.current != .file(x.path) && c.pool.contains(c.state.current!),
                  "next through history skips a photo whose source was unticked")
            let moved = extra.appendingPathComponent("renamed.jpg")
            try! fm.moveItem(at: x, to: moved)
            c.rescan(); await settle()
            check(c.state.starred.contains(.file(moved.path)) && !c.state.starred.contains(.file(x.path)),
                  "a star follows its file when the file is renamed")
            c.toggleStarredOnly()   // main is the only ticked source; the renamed star lives in the unticked one
            check(!c.pool.isEmpty && c.pool == c.ticked.intersection(c.state.starred) && !c.pool.contains(.file(moved.path)),
                  "\"Starred Only\" shows the starred photos of the ticked sources, not a star from an unticked one")
            c.toggleStarredOnly()

            // Honest status: a folder with nothing but a portrait photo.
            let tall = home.appendingPathComponent("portrait")
            try? fm.createDirectory(at: tall, withIntermediateDirectories: true)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            try! rep.representation(using: .png, properties: [:])!.write(to: tall.appendingPathComponent("tall.png"))
            c.addFolders([tall]); await settle()
            let before = c.state.current
            c.state.portrait = .skip
            c.solo(source(tall)); c.next(); await settle()
            let stuck = NSMenu()
            menu.menuNeedsUpdate(stuck)
            print("[header] " + header(stuck))
            check(c.problem != nil && header(stuck).contains(c.problem!), "an all-portrait folder: the header says why nothing is shown")
            check(c.state.current == before, "…and the photo on screen stays")
            check(stuck.items.contains { $0.title == L("Next", "下一张") && $0.isEnabled }, "…and Next stays enabled, as a retry")
            snapshot(stuck.items.first?.view, to: "header-problem.png")
            let wide = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
                                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            try! wide.representation(using: .png, properties: [:])!.write(to: tall.appendingPathComponent("tall.png"))
            c.next(); await settle()
            check(c.problem == nil && c.state.current == .file(tall.appendingPathComponent("tall.png").path),
                  "once the photo is fixed in place, Next rescans and shows it")

            // "Starred Only" with no star in the ticked sources.
            c.toggleStarredOnly()
            let none = NSMenu()
            menu.menuNeedsUpdate(none)
            print("[header] " + header(none))
            check(c.pool.isEmpty && header(none).contains(L("No starred photos in the ticked sources", "所选来源中没有已标星的照片"))
                  && none.items.contains { $0.title == L("Next", "下一张") && !$0.isEnabled },
                  "\"Starred Only\" with nothing starred in the ticked sources says so")
            snapshot(none.items.first?.view, to: "header-starred.png")
            c.toggleStar()
            check(c.pool == [c.state.current!], "…and starring a photo there brings it back")
            c.toggleStar(); c.toggleStarredOnly()

            // Portrait photos: fitted on a blurred background unless Settings say skip.
            try! rep.representation(using: .png, properties: [:])!.write(to: tall.appendingPathComponent("tall.png"))
            c.state.portrait = .blur
            c.next(); await settle()
            let px = NSScreen.screens[0].frame.size, scale = NSScreen.screens[0].backingScaleFactor
            let made = c.currentURL.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
                .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
            check(c.problem == nil && c.state.current == .file(tall.appendingPathComponent("tall.png").path)
                  && c.currentURL!.lastPathComponent.contains("-fit")
                  && made?[kCGImagePropertyPixelWidth] as? Int == Int((px.width * scale).rounded())
                  && made?[kCGImagePropertyPixelHeight] as? Int == Int((px.height * scale).rounded()),
                  "a portrait photo is shown whole on a blurred background, rendered at the screen's size (\(c.currentURL!.lastPathComponent))")

            // A file that is not an image must not become the wallpaper.
            let bad = home.appendingPathComponent("bad")
            try? fm.createDirectory(at: bad, withIntermediateDirectories: true)
            try! Data((0..<4096).map { _ in UInt8.random(in: 0...255) }).write(to: bad.appendingPathComponent("noise.jpg"))
            c.addFolders([bad]); await settle()
            let shown = c.state.current, shownURL = c.currentURL
            c.solo(source(bad)); c.next(); await settle()
            check(c.state.current == shown && c.currentURL == shownURL && onScreen() == shownURL?.path && c.problem != nil,
                  "a .jpg that does not decode is not shown or recorded, and the header says so: \(c.problem ?? "")")
            c.rescan(); await settle()
            check(c.problem == nil, "a completed rescan clears the message")
            c.rescan(); c.next(); await settle()
            check(c.problem != nil, "…but a scan running alongside a failed pick does not hide that pick's message")
            c.rescan(); await settle()

            // A pick that is still copying when its source gets unticked is dropped.
            c.solo(main); c.next(); await Task.yield()
            c.solo(source(extra)); await settle()
            check(c.pool.contains(c.state.current!), "a pick that finishes after its source was unticked is not shown")

            if Library.photosAuthorized {
                c.addAlbum(id: "00000000-0000-0000-0000-000000000000/L0/040", name: "gone"); await settle()
                check(c.status[c.state.sources.last!.id] == .deleted, "a Photos album that no longer exists is marked deleted, not offline")
                c.remove(c.state.sources.last!.id)
            }
            c.enableAll()
            check(c.problem == nil, "no message is left behind")

            if Library.photosAuthorized {
                let albums = Library.albums()
                check(albums.allSatisfy { $0.count > 0 }, "the album picker lists only albums with images (\(albums.count) of them)")
            }

            // The Finder service hands over a pasteboard of file URLs; only folders are added.
            let dropped = home.appendingPathComponent("from-finder")
            try? fm.createDirectory(at: dropped, withIntermediateDirectories: true)
            let pb = NSPasteboard(name: NSPasteboard.Name("finch-selftest"))
            pb.clearContents()
            pb.writeObjects([dropped as NSURL, moved as NSURL])
            let count = c.state.sources.count
            var failure = NSString()
            withUnsafeMutablePointer(to: &failure) { menu.addToFinch(pb, userData: "", error: AutoreleasingUnsafeMutablePointer($0)) }
            await settle()
            check(c.state.sources.count == count + 1 && c.status[source(dropped)] == .ok, "the Finder service adds a folder and ignores a file")

            let m = NSMenu()
            menu.menuNeedsUpdate(m)
            print("--- menu")
            dump(m, indent: "")
            snapshot(m.items.first?.view, to: "header.png")
            snapshot(settings, to: "settings.png")

            // Relaunches: a fresh Coordinator on the same home does what a new process would do.
            // `c` is not touched from here on.
            await settle()
            let due = c.state.nextChange!
            let c2 = Coordinator(); c2.start(); await settle()
            check(c2.state.current == c.state.current && abs(c2.nextFire!.timeIntervalSince(due)) < 0.5,
                  "relaunch keeps the photo and waits for the remainder of the interval, not a full one")
            var s = c2.state
            s.nextChange = Date().addingTimeInterval(-60)
            try! store.save(s)
            let c3 = Coordinator(); c3.start(); await settle()
            check(c3.state.current != s.current && abs(c3.nextFire!.timeIntervalSinceNow - s.interval) < 5,
                  "relaunch after the deadline has passed changes once and starts a new interval")
            let cache = home.appendingPathComponent("Cache")
            s = c3.state
            try! fm.removeItem(at: cache)
            let c3b = Coordinator(); c3b.start(); await settle()
            check(c3b.state.current == s.current && c3b.currentURL.map { fm.fileExists(atPath: $0.path) } == true
                  && abs(c3b.nextFire!.timeIntervalSince(s.nextChange!)) < 0.5,
                  "relaunch with an empty cache shows the same photo again and keeps the deadline")
            s.paused = true; s.nextChange = nil
            try! store.save(s)
            try! fm.removeItem(at: cache)
            let c4 = Coordinator(); c4.start(); await settle()
            check(c4.state.current == s.current && c4.currentURL.map { fm.fileExists(atPath: $0.path) } == true
                  && onScreen() == c4.currentURL?.path && c4.nextFire == nil,
                  "paused relaunch with an empty cache shows the same photo again")
            s.push(.file("/nonexistent-finch-test/gone.jpg"))
            try! store.save(s)
            try! fm.removeItem(at: cache)
            let c5 = Coordinator(); c5.start(); await settle()
            check(c5.state.current == s.current && c5.currentURL == nil && c5.state.history == s.history,
                  "paused relaunch whose photo is unavailable holds instead of advancing")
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
        window.appearance = NSAppearance(named: .aqua)   // the bitmap is white, so dark-mode text would vanish
        window.contentView?.addSubview(view)
        window.contentView?.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: home).appendingPathComponent(name))
    }
}
