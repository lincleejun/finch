// Self-check for FinchCore. Run: swift run FinchCheck
// (Plain executable: XCTest and Swift Testing need full Xcode.)
import Foundation
import FinchCore

func expect(_ ok: Bool, line: Int = #line) {
    if !ok { print("FAILED at CoreTests line \(line)"); exit(1) }
}

enum Checks {
    static func testDeckDrawsEveryPhotoOnceBeforeRepeating() throws {
        let pool = Set((0..<50).map { PhotoRef.file("/p/\($0).jpg") })
        var deck = Deck()
        var first: [PhotoRef] = []
        for _ in 0..<50 { first.append(deck.draw(from: pool, current: first.last)!) }
        expect(Set(first) == pool)
        // The first draw of the next round never repeats the photo on screen.
        expect(deck.draw(from: pool, current: first.last) != first.last)
    }

    static func testDeckPicksUpPhotosAddedLater() throws {
        var deck = Deck()
        let a = PhotoRef.file("/a.jpg"), b = PhotoRef.file("/b.jpg")
        expect(deck.draw(from: [a], current: nil) == a)
        expect(deck.draw(from: [a, b], current: a) == b)
        expect(deck.draw(from: [], current: b) == nil)
    }

    static func testHistoryIsCappedAndCursorFollows() throws {
        var s = AppState()
        for i in 0..<30 { s.push(.file("/\(i).jpg")) }
        expect(s.history.count == AppState.historyLimit)
        expect(s.current == .file("/29.jpg"))
    }

    static func testStateSurvivesRoundTripAndMissingKeys() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("finch-\(UUID()).json")
        let store = Store(url: url)
        var s = AppState()
        s.sources = [Source(folder: "/Volumes/X/photos", bookmark: nil), Source(album: "A/L0/040", name: "Iceland")]
        s.toggleStar(.asset("B/L0/001")); s.paused = true; s.interval = 300; s.push(.file("/x.jpg"))
        s.hotkeys["star"] = Hotkey(keyCode: 1, modifiers: (1 << 18) | (1 << 19), key: "s")
        s.nextChange = Date(timeIntervalSince1970: 1_800_000_000.25); s.starBookmarks["/x.jpg"] = Data([1, 2, 3])
        try store.save(s)
        expect(store.load() == s)   // includes the deadline, so a long interval survives a restart
        expect(s.hotkeys["star"]?.display == "⌃⌥S")

        try Data(#"{"starred":[{"kind":"file","id":"/keep.jpg"}],"futureKey":1}"#.utf8).write(to: url)
        let old = store.load()
        expect(old.starred == [.file("/keep.jpg")])
        expect(old.interval == 900)
        expect(old.allowICloud && old.nextChange == nil && old.starBookmarks.isEmpty)   // defaults for new keys
        try Data(#"{"allowICloud":false}"#.utf8).write(to: url)
        expect(!store.load().allowICloud)   // a saved choice wins over the new default

        // Older state files: the portrait switch maps onto the three-way choice, and the retired
        // "starredEnabled" is ignored. Nothing here may make the file unreadable.
        expect(old.portrait == .blur && !old.starredOnly)
        func load(_ json: String) throws -> AppState { try Data(json.utf8).write(to: url); return store.load() }
        expect(try load(#"{"skipPortrait":true,"starredEnabled":false,"starred":[{"kind":"file","id":"/k.jpg"}]}"#).portrait == .skip)
        expect(try load(#"{"skipPortrait":false}"#).portrait == .crop)
        expect(try load(#"{"skipPortrait":true,"portrait":"crop"}"#).portrait == .crop)   // the new key wins
        let odd = try load(#"{"portrait":"mosaic","starredEnabled":false,"starred":[{"kind":"file","id":"/k.jpg"}]}"#)
        expect(odd.portrait == .blur && odd.starred == [.file("/k.jpg")] && !odd.starredOnly)
        s.portrait = .skip; s.starredOnly = true
        try store.save(s)
        expect(store.load() == s)
        expect(!(try String(contentsOf: url)).contains("skipPortrait"))

        try Data("not json".utf8).write(to: url)
        expect(store.load() == AppState())
        expect(!FileManager.default.fileExists(atPath: url.path)) // moved aside, not overwritten
    }

    static func testNextThroughHistorySkipsPhotosNoLongerInThePool() throws {
        var s = AppState()
        let a = PhotoRef.file("/a.jpg"), b = PhotoRef.file("/b.jpg"), c = PhotoRef.file("/c.jpg")
        for p in [a, b, c] { s.push(p) }
        s.cursor = 0
        expect(s.forwardIndex(in: [a, b, c]) == 1)
        expect(s.forwardIndex(in: [a, c]) == 2)   // b's source was unticked
        expect(s.forwardIndex(in: [a]) == nil)    // draw a new photo instead
        s.cursor = 2
        expect(s.forwardIndex(in: [a, b, c]) == nil)
    }

    static func testDuplicateShortcutNamesItsOwner() throws {
        var s = AppState()
        let k = Hotkey(keyCode: 124, modifiers: 1 << 18, key: "x")
        s.hotkeys["next"] = k
        expect(s.hotkeyOwner(of: Hotkey(keyCode: 124, modifiers: 1 << 18, key: "y"), except: "star") == "next")
        expect(s.hotkeyOwner(of: k, except: "next") == nil)   // re-assigning the same action is fine
        expect(s.hotkeyOwner(of: Hotkey(keyCode: 124, modifiers: 1 << 19, key: "x"), except: "star") == nil)
    }

    static func testStarFollowsAMovedFile() throws {
        var s = AppState()
        s.push(.file("/old.jpg")); s.toggleStar(.file("/old.jpg")); s.starBookmarks["/old.jpg"] = Data([1])
        s.relocate("/old.jpg", to: "/new.jpg")
        expect(s.starred == [.file("/new.jpg")] && s.current == .file("/new.jpg"))
        expect(s.starBookmarks == ["/new.jpg": Data([1])])
        s.toggleStar(.file("/new.jpg"))
        expect(s.starred.isEmpty && s.starBookmarks.isEmpty)   // unstarring drops the bookmark
    }
}

try Checks.testNextThroughHistorySkipsPhotosNoLongerInThePool()
try Checks.testDuplicateShortcutNamesItsOwner()
try Checks.testStarFollowsAMovedFile()
try Checks.testDeckDrawsEveryPhotoOnceBeforeRepeating()
try Checks.testDeckPicksUpPhotosAddedLater()
try Checks.testHistoryIsCappedAndCursorFollows()
try Checks.testStateSurvivesRoundTripAndMissingKeys()
print("FinchCore self-check passed")
