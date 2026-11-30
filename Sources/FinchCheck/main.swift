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
        s.sources = [Source(folder: "/Volumes/X/birds", bookmark: nil), Source(album: "A/L0/040", name: "Iceland")]
        s.toggleStar(.asset("B/L0/001")); s.paused = true; s.interval = 300; s.push(.file("/x.jpg"))
        s.hotkeys["star"] = Hotkey(keyCode: 1, modifiers: (1 << 18) | (1 << 19), key: "s")
        store.save(s)
        expect(store.load() == s)
        expect(s.hotkeys["star"]?.display == "⌃⌥S")

        try Data(#"{"starred":[{"kind":"file","id":"/keep.jpg"}],"futureKey":1}"#.utf8).write(to: url)
        let old = store.load()
        expect(old.starred == [.file("/keep.jpg")])
        expect(old.interval == 900)

        try Data("not json".utf8).write(to: url)
        expect(store.load() == AppState())
        expect(!FileManager.default.fileExists(atPath: url.path)) // moved aside, not overwritten
    }
}

try Checks.testDeckDrawsEveryPhotoOnceBeforeRepeating()
try Checks.testDeckPicksUpPhotosAddedLater()
try Checks.testHistoryIsCappedAndCursorFollows()
try Checks.testStateSurvivesRoundTripAndMissingKeys()
print("FinchCore self-check passed")
