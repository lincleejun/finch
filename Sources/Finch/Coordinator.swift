import AppKit
import FinchCore
import Photos
import ServiceManagement

/// Owns the state and decides which photo is on screen.
@MainActor
final class Coordinator: ObservableObject {
    static let intervals: [TimeInterval] = [60, 300, 900, 1800, 3600, 86400]

    @Published var state: AppState {
        didSet {
            guard state != oldValue else { return }
            store.save(state)
            if state.fill != oldValue.fill, let url = currentURL { Wallpaper.apply(url, fill: state.fill, force: true) }
            if state.hotkeys != oldValue.hotkeys { registerHotkeys() }
            // Settings edits sources directly; start showing photos if this made the pool usable.
            if state.sources.map(\.enabled) != oldValue.sources.map(\.enabled) || state.starredEnabled != oldValue.starredEnabled {
                DispatchQueue.main.async { MainActor.assumeIsolated { self.poolChanged() } }
            }
            onChange?()
        }
    }
    @Published private(set) var index: [UUID: [PhotoRef]] = [:]
    @Published private(set) var status: [UUID: SourceStatus] = [:]
    @Published private(set) var cacheBytes = 0
    @Published private(set) var hotkeyConflicts: Set<String> = []

    private(set) var nextFire: Date?
    private(set) var currentURL: URL?
    var onChange: (() -> Void)?

    private let store: Store
    private let cacheDir: URL
    private var deck = Deck()
    private var timer: Timer?
    private var generation = 0   // drops results of superseded async work

    init() {
        let fm = FileManager.default
        // FINCH_HOME keeps a development or test run away from the real state.
        let home = ProcessInfo.processInfo.environment["FINCH_HOME"].map { URL(fileURLWithPath: $0) }
        let support = home ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Finch")
        cacheDir = home?.appendingPathComponent("Cache")
            ?? fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Finch")
        store = Store(url: support.appendingPathComponent("state.json"))
        state = store.load()
    }

    func start() {
        log("start: \(state.sources.count) sources, current=\(state.current?.id ?? "none")")
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reapply(reason: "space changed") }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reapply(reason: "woke"); self?.catchUpAfterSleep() }
        }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rescan() }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reapply(reason: "displays changed") } }

        if let p = state.current { currentURL = Library.cached(p, in: cacheDir) }
        reapply(reason: "launch")
        registerHotkeys()
        refreshCacheSize()
        rescan()
        schedule()
    }

    // MARK: Pool

    var pool: Set<PhotoRef> {
        var p = Set<PhotoRef>()
        for s in state.sources where s.enabled { p.formUnion(index[s.id] ?? []) }
        if state.starredEnabled { p.formUnion(state.starred) }
        return p
    }

    func sourceName(for p: PhotoRef) -> String {
        if let s = state.sources.first(where: { index[$0.id]?.contains(p) == true }) { return s.name }
        return state.isStarred(p) ? L("Starred", "已标星") : ""
    }

    func rescan() {
        let sources = state.sources
        DispatchQueue.global(qos: .utility).async {
            let results = sources.map { ($0.id, Library.scan($0)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.index = Dictionary(uniqueKeysWithValues: results.map { ($0.0, $0.1.refs) })
                    self.status = Dictionary(uniqueKeysWithValues: results.map { ($0.0, $0.1.status) })
                    for (id, r) in results {
                        if let i = self.state.sources.firstIndex(where: { $0.id == id }),
                           let path = r.path, self.state.sources[i].path != path {
                            self.state.sources[i].path = path
                        }
                    }
                    log("scan: " + results.map { "\($0.1.refs.count) \($0.1.status)" }.joined(separator: ", "))
                    self.poolChanged()
                }
            }
        }
    }

    /// A pool change only affects the next pick; it never replaces the photo on screen
    /// and never restarts a running timer.
    private func poolChanged() {
        if currentURL == nil, !pool.isEmpty { next() } else if timer == nil { schedule() }
        onChange?()
    }

    // MARK: Sources

    func addFolders(_ urls: [URL]) {
        for url in urls where !state.sources.contains(where: { $0.path == url.path }) {
            state.sources.append(Source(folder: url.path, bookmark: try? url.bookmarkData()))
        }
        rescan()
    }

    func addAlbum(id: String, name: String) {
        guard !state.sources.contains(where: { $0.albumID == id }) else { return }
        state.sources.append(Source(album: id, name: name))
        rescan()
    }

    /// Stars are kept: they live in their own list, not in the source.
    func remove(_ id: UUID) {
        state.sources.removeAll { $0.id == id }
        index[id] = nil
        status[id] = nil
    }

    func toggle(_ id: UUID) {
        guard let i = state.sources.firstIndex(where: { $0.id == id }) else { return }
        state.sources[i].enabled.toggle()
        poolChanged()
    }

    func toggleStarred() { state.starredEnabled.toggle(); poolChanged() }

    /// nil means "only Starred".
    func solo(_ id: UUID?) {
        for i in state.sources.indices { state.sources[i].enabled = state.sources[i].id == id }
        state.starredEnabled = id == nil
        poolChanged()
    }

    func requestPhotos() async -> Bool {
        if !Library.photosAuthorized { _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        if Library.photosAuthorized { rescan() }
        return Library.photosAuthorized
    }

    // MARK: Showing photos

    func next() { run { gen in await self.advance(gen) } }

    func previous() {
        run { gen in
            var i = self.state.cursor - 1
            while i >= 0 {
                if let url = await self.materialize(self.state.history[i]) {
                    guard gen == self.generation else { return }
                    self.state.cursor = i
                    self.commit(url)
                    return
                }
                i -= 1
            }
        }
    }

    var canGoBack: Bool { state.cursor > 0 }

    private func run(_ work: @escaping (Int) async -> Void) {
        generation += 1
        let gen = generation
        Task { await work(gen) }
    }

    private func advance(_ gen: Int) async {
        // After "previous", "next" walks forward through history before drawing new photos.
        if state.cursor < state.history.count - 1, let url = await materialize(state.history[state.cursor + 1]) {
            guard gen == generation else { return }
            state.cursor += 1
            commit(url)
            return
        }
        let pool = self.pool
        let skipPortrait = state.skipPortrait
        for _ in 0..<pool.count {
            guard let p = deck.draw(from: pool, current: state.current) else { break }
            if skipPortrait, await Task.detached(operation: { Library.isPortrait(p) }).value { log("skip portrait \(p.id)"); continue }
            guard let url = await materialize(p) else { log("unavailable \(p.id)"); continue }   // offline, deleted, iCloud-only
            guard gen == generation else { return }
            state.push(p)
            commit(url)
            return
        }
        guard gen == generation else { return }
        schedule()   // nothing usable right now: hold the current photo and try again later
    }

    private func materialize(_ p: PhotoRef) async -> URL? {
        let dir = cacheDir, net = state.allowICloud
        return await Task.detached { await Library.materialize(p, in: dir, allowNetwork: net) }.value
    }

    private func commit(_ url: URL) {
        log("show \(state.current?.id ?? "?") via \(url.lastPathComponent)")
        currentURL = url
        Wallpaper.apply(url, fill: state.fill)
        schedule()
        pruneCache()
        onChange?()
    }

    /// Called on Space change, wake and display change. Works while paused: it re-sets the
    /// same photo, it does not pick a new one.
    func reapply(reason: String) {
        guard let url = currentURL else { return }
        if debugLogging {
            let shown = NSScreen.screens.map { NSWorkspace.shared.desktopImageURL(for: $0)?.lastPathComponent ?? "nil" }
            log("\(reason): system shows \(shown), want \(url.lastPathComponent)")
        }
        Wallpaper.apply(url, fill: state.fill)
    }

    // MARK: Timer

    /// Starts one full interval from now. A one-shot timer fires at most once after sleep,
    /// so waking never replays missed changes.
    private func schedule() {
        guard !state.paused, !pool.isEmpty else {
            timer?.invalidate()
            timer = nil
            nextFire = nil
            return
        }
        arm(Date().addingTimeInterval(state.interval))
    }

    private func arm(_ fire: Date) {
        timer?.invalidate()
        let t = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        nextFire = fire
    }

    /// Timers may not count time spent asleep, so after waking compare against the wall clock:
    /// change once if the moment has passed, otherwise wait for the remainder.
    private func catchUpAfterSleep() {
        guard let fire = nextFire else { return }
        if fire <= Date() { next() } else { arm(fire) }
    }

    func togglePause() { state.paused.toggle(); schedule(); onChange?() }
    func setInterval(_ seconds: TimeInterval) { state.interval = seconds; schedule() }

    // MARK: Current photo

    func toggleStar() {
        guard let p = state.current else { return }
        state.toggleStar(p)
    }

    func reveal() {
        guard let p = state.current else { return }
        switch p.kind {
        case .file:
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.id)])
        case .asset:
            let id = p.id.replacingOccurrences(of: "\"", with: "")
            let script = "tell application \"Photos\"\nactivate\nspotlight media item id \"\(id)\"\nend tell"
            var error: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&error)
            if error != nil, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") {
                NSWorkspace.shared.open(app)
            }
        }
    }

    // MARK: Cache

    /// Keeps only the copies of the photos in history, so the cache never exceeds 20 files.
    private func pruneCache() {
        let keep = Set(state.history.map(Library.cacheKey))
        removeCache { !keep.contains($0) }
    }

    func clearCache() {
        let keep = state.current.map(Library.cacheKey)
        removeCache { $0 != keep }
    }

    private func removeCache(where shouldRemove: (String) -> Bool) {
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)) ?? []
        for f in files where shouldRemove(f.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
        refreshCacheSize()
    }

    private func refreshCacheSize() {
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        cacheBytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: Hotkeys and login item

    private func registerHotkeys() {
        let actions: [String: () -> Void] = [
            "star": { [weak self] in self?.toggleStar() },
            "next": { [weak self] in self?.next() },
            "previous": { [weak self] in self?.previous() },
            "pause": { [weak self] in self?.togglePause() },
        ]
        hotkeyConflicts = Hotkeys.shared.register(state.hotkeys.compactMap { name, key in
            actions[name].map { (name, key, $0) }
        })
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        }
    }
}
