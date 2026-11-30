import Foundation

/// One photo: a file path, or a Photos asset localIdentifier.
public struct PhotoRef: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case file, asset }
    public var kind: Kind
    public var id: String

    public init(kind: Kind, id: String) { self.kind = kind; self.id = id }
    public static func file(_ path: String) -> PhotoRef { .init(kind: .file, id: path) }
    public static func asset(_ id: String) -> PhotoRef { .init(kind: .asset, id: id) }
}

/// A folder (scanned recursively) or a Photos album.
public struct Source: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case folder, album }
    public var id: UUID
    public var kind: Kind
    public var name: String
    public var path: String?
    public var bookmark: Data?
    public var albumID: String?
    public var enabled: Bool

    public init(folder path: String, bookmark: Data?) {
        id = UUID(); kind = .folder; name = (path as NSString).lastPathComponent
        self.path = path; self.bookmark = bookmark; enabled = true
    }
    public init(album id: String, name: String) {
        self.id = UUID(); kind = .album; self.name = name; albumID = id; enabled = true
    }
}

public struct Hotkey: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt   // NSEvent.ModifierFlags raw value
    public var key: String       // charactersIgnoringModifiers, lowercased

    public init(keyCode: UInt32, modifiers: UInt, key: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.key = key
    }

    public var display: String {
        var s = ""
        if modifiers & (1 << 18) != 0 { s += "⌃" }
        if modifiers & (1 << 19) != 0 { s += "⌥" }
        if modifiers & (1 << 17) != 0 { s += "⇧" }
        if modifiers & (1 << 20) != 0 { s += "⌘" }
        let names: [UInt32: String] = [123: "←", 124: "→", 125: "↓", 126: "↑", 49: "Space", 36: "↩", 48: "⇥"]
        return s + (names[keyCode] ?? key.uppercased())
    }
}

/// What to do with a portrait photo on a landscape screen.
public enum PortraitMode: String, Codable, Sendable { case blur, skip, crop }

public struct AppState: Codable, Equatable, Sendable {
    public static let historyLimit = 20

    public var sources: [Source] = []
    public var starred: [PhotoRef] = []
    public var starredOnly = false   // filter: of the ticked sources, show only starred photos
    public var interval: TimeInterval = 900
    public var paused = false
    public var history: [PhotoRef] = []   // oldest first
    public var cursor = -1                // index of the photo on screen
    public var fill = true
    public var portrait = PortraitMode.blur
    public var allowICloud = true
    public var hotkeys: [String: Hotkey] = [:]
    public var nextChange: Date?                    // when the timer is due; survives restarts
    public var starBookmarks: [String: Data] = [:]  // starred file path -> bookmark, to follow moves

    public init() {}

    // Tolerate missing keys so a newer or older state file never wipes stars.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws {
            if let v = try c.decodeIfPresent(T.self, forKey: key) { value = v }
        }
        try get(.sources, &sources); try get(.starred, &starred)
        try get(.starredOnly, &starredOnly); try get(.interval, &interval)
        try get(.paused, &paused); try get(.history, &history); try get(.cursor, &cursor)
        try get(.fill, &fill)
        // "portrait" replaced the older "skipPortrait" switch. An unknown value falls back instead of
        // making the whole file unreadable.
        if let raw = try? c.decodeIfPresent(String.self, forKey: .portrait), let mode = PortraitMode(rawValue: raw) {
            portrait = mode
        } else if let skip = try? decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(Bool.self, forKey: .skipPortrait) {
            portrait = skip ? .skip : .crop
        }
        try get(.allowICloud, &allowICloud); try get(.hotkeys, &hotkeys)
        try get(.nextChange, &nextChange); try get(.starBookmarks, &starBookmarks)
        if !history.indices.contains(cursor) { cursor = history.count - 1 }
    }

    private enum LegacyKeys: String, CodingKey { case skipPortrait }

    public var current: PhotoRef? { history.indices.contains(cursor) ? history[cursor] : nil }

    /// Append a newly shown photo and point the cursor at it.
    public mutating func push(_ p: PhotoRef) {
        history.append(p)
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
        cursor = history.count - 1
    }

    public func isStarred(_ p: PhotoRef) -> Bool { starred.contains(p) }

    public mutating func toggleStar(_ p: PhotoRef) {
        if let i = starred.firstIndex(of: p) { starred.remove(at: i); starBookmarks[p.id] = nil } else { starred.append(p) }
    }

    /// Where "next" goes after "previous": the nearest later history entry that is still in the pool.
    public func forwardIndex(in pool: Set<PhotoRef>) -> Int? {
        history.indices.first { $0 > cursor && pool.contains(history[$0]) }
    }

    /// The other action that already uses this key combination, if any.
    public func hotkeyOwner(of key: Hotkey, except name: String) -> String? {
        hotkeys.keys.sorted().first { $0 != name && hotkeys[$0]!.keyCode == key.keyCode && hotkeys[$0]!.modifiers == key.modifiers }
    }

    /// A starred file moved: keep the star, the bookmark and the history pointing at it.
    public mutating func relocate(_ old: String, to new: String) {
        let a = PhotoRef.file(old), b = PhotoRef.file(new)
        starred = starred.map { $0 == a ? b : $0 }
        history = history.map { $0 == a ? b : $0 }
        starBookmarks[new] = starBookmarks.removeValue(forKey: old)
    }
}

/// Shuffle without repeats: every photo in the pool is drawn once before any repeats.
public struct Deck: Sendable {
    private var seen: Set<PhotoRef> = []
    public init() {}

    // ponytail: O(pool) set subtraction per draw; keep a shuffled array if pools reach ~1M photos.
    public mutating func draw(from pool: Set<PhotoRef>, current: PhotoRef?) -> PhotoRef? {
        var candidates = pool.subtracting(seen)
        if candidates.isEmpty {
            seen = []
            candidates = pool
            if candidates.count > 1, let current { candidates.remove(current) }
        }
        guard let pick = candidates.randomElement() else { return nil }
        seen.insert(pick)
        return pick
    }
}

public struct Store: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() -> AppState {
        guard let data = try? Data(contentsOf: url) else { return AppState() }
        do { return try JSONDecoder().decode(AppState.self, from: data) } catch {
            // Never overwrite a file we could not read: keep it aside.
            let aside = url.deletingLastPathComponent()
                .appendingPathComponent("state.unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            return AppState()
        }
    }

    public func save(_ state: AppState) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(state)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
