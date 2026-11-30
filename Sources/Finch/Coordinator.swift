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
            do { try store.save(state) } catch { log("could not save state: \(error)") }
            if state.fill != oldValue.fill || state.portrait != oldValue.portrait { refit() }
            if state.hotkeys != oldValue.hotkeys { registerHotkeys() }
            // Settings edits these directly; what the next pick can use has changed, so try again.
            if state.sources.map(\.enabled) != oldValue.sources.map(\.enabled) || state.starredOnly != oldValue.starredOnly
                || (state.starredOnly && state.starred != oldValue.starred)
                || state.portrait != oldValue.portrait || state.allowICloud != oldValue.allowICloud {
                problem = nil
                DispatchQueue.main.async { MainActor.assumeIsolated { self.poolChanged() } }
            }
            onChange?()
        }
    }
    @Published private(set) var index: [UUID: [PhotoRef]] = [:]
    @Published private(set) var status: [UUID: SourceStatus] = [:]
    @Published private(set) var cacheBytes = 0
    @Published private(set) var hotkeyConflicts: Set<String> = []
    /// Why the last pick found nothing to show; nil when all is well.
    @Published private(set) var problem: String?

    private(set) var nextFire: Date?
    private(set) var currentURL: URL?
    private(set) var thumbnail: CGImage?   // for the menu header; made off the main thread, once per photo
    var onChange: (() -> Void)?
    var onStarHotkey: (() -> Void)?

    private let store: Store
    private let cacheDir: URL
    private var deck = Deck()
    private var timer: Timer?
    private var generation = 0   // drops results of superseded async work
    private var work: Task<Void, Never>?
    private var fullScan = (running: false, again: false)
    private var pickAfterScan = false
    private var problemGen = 0   // the pick that set `problem`
    private var scanSeq = 0
    private var applied: [UUID: Int] = [:]   // per source: the newest scan whose result is in `index`
    private var lastScan = Date.distantPast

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
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let volume = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                let mounted = note.name == NSWorkspace.didMountNotification
                MainActor.assumeIsolated { self?.volumeChanged(volume, mounted: mounted) }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reapply(reason: "displays changed") } }

        if let p = state.current, let url = Library.cached(p, in: cacheDir) {
            currentURL = url
            Task {
                let thumb = await Task.detached { Library.thumbnail(url, maxPixel: 320) }.value
                if currentURL == url { thumbnail = thumb }
            }
        }
        reapply(reason: "launch")
        registerHotkeys()
        refreshCacheSize()
        rescan()   // the timer is armed in poolChanged(), once the pool is known
    }

    // MARK: Pool

    /// Every photo in the ticked sources.
    var ticked: Set<PhotoRef> {
        var p = Set<PhotoRef>()
        for s in state.sources where s.enabled { p.formUnion(index[s.id] ?? []) }
        return p
    }

    /// What the next pick chooses from. "Starred Only" is a filter on the ticked sources: stars from
    /// removed or unticked sources stay stored but are not shown.
    var pool: Set<PhotoRef> { state.starredOnly ? ticked.intersection(state.starred) : ticked }

    func sourceName(for p: PhotoRef) -> String {
        if let s = state.sources.first(where: { index[$0.id]?.contains(p) == true }) { return s.name }
        return state.isStarred(p) ? L("Starred", "已标星") : ""
    }

    /// Scans all sources, or only the given ones, and merges the results. Full scans never overlap:
    /// one asked for while another runs becomes a single follow-up.
    func rescan(_ only: [Source]? = nil) {
        let sources = only ?? state.sources
        if only == nil {
            if fullScan.running { fullScan.again = true; return }
            fullScan.running = true
            lastScan = Date()
        } else if sources.isEmpty { return }
        scanSeq += 1
        let seq = scanSeq, bookmarks = state.starBookmarks, picksBefore = generation
        let unmarked = state.starred.filter { $0.kind == .file && bookmarks[$0.id] == nil }.map(\.id)
        DispatchQueue.global(qos: .utility).async {
            let results = sources.map { ($0.id, Library.scan($0)) }
            let moved = Library.movedStars(bookmarks)
            // Stars from before bookmarks existed, or made while the file was unreachable, get one now.
            let fresh = unmarked.compactMap { path in (try? URL(fileURLWithPath: path).bookmarkData()).map { (path, $0) } }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Scans can finish out of order: an older one never overwrites a newer result for a source.
                    for (id, r) in results where seq > self.applied[id] ?? 0 {
                        guard let i = self.state.sources.firstIndex(where: { $0.id == id }) else { continue }
                        self.applied[id] = seq
                        self.index[id] = r.refs
                        self.status[id] = r.status
                        if let path = r.path, self.state.sources[i].path != path { self.state.sources[i].path = path }
                    }
                    var s = self.state
                    for (old, new) in moved where s.starBookmarks[old] != nil {
                        log("starred file moved: \(old) -> \(new)")
                        s.relocate(old, to: new)
                    }
                    for (path, b) in fresh where s.isStarred(.file(path)) && s.starBookmarks[path] == nil { s.starBookmarks[path] = b }
                    self.state = s
                    log("scan: " + results.map { "\($0.1.refs.count) \($0.1.status)" }.joined(separator: ", "))
                    // The next pick finds out afresh. A message from a pick made during this scan stays.
                    if self.problemGen <= picksBefore { self.problem = nil }
                    if self.pickAfterScan, self.currentURL != nil { self.run { gen in await self.advance(gen) } } else { self.poolChanged() }
                    self.pickAfterScan = false
                    if only == nil {
                        self.fullScan.running = false
                        if self.fullScan.again { self.fullScan.again = false; self.rescan() }
                    }
                }
            }
        }
    }

    /// A volume came or went: rescan only the folders on it, plus, on mount, the folders that are
    /// offline (a renamed volume comes back under another path). Scanning never mounts anything, so
    /// an ejected volume stays ejected.
    private func volumeChanged(_ volume: String?, mounted: Bool) {
        log("volume \(mounted ? "mounted" : "unmounted"): \(volume ?? "?")")
        rescan(state.sources.filter { s in
            guard s.kind == .folder, let path = s.path else { return false }
            guard let volume else { return true }
            return path == volume || path.hasPrefix(volume + "/") || (mounted && status[s.id] != .ok)
        })
    }

    /// A pool change only affects the next pick; it never replaces the photo on screen
    /// and never restarts a running timer.
    private func poolChanged() {
        if currentURL == nil, let p = state.current {
            restore(p)
        } else if currentURL == nil, !pool.isEmpty {
            if problem == nil { next() }   // with a problem and nothing changed, the timer retries
        } else if timer == nil {
            resumeTimer()
        }
        onChange?()
    }

    /// The saved current photo has no local copy (cache cleared, first launch on this Mac): fetch it
    /// again instead of showing a different photo. If it is unavailable, hold while paused and try
    /// again when the pool changes; otherwise move on.
    private func restore(_ p: PhotoRef) {
        run { gen in
            let fetch = await self.materialize(p)
            guard gen == self.generation else { return }
            if case .ok(let url, let thumb) = fetch {
                log("restored \(p.id)")
                self.currentURL = url
                self.thumbnail = thumb
                Wallpaper.apply(url, fill: self.state.fill)
                if self.timer == nil { self.resumeTimer() }
                self.onChange?()
            } else if !self.state.paused {
                await self.advance(gen)
            }
        }
    }

    // MARK: Sources

    /// Folders handed over by Finder: the "Add to Finch Wallpapers" service, a drop on the app icon,
    /// or `open -a Finch <folder>`.
    func open(_ urls: [URL]) {
        log("open: \(urls.map(\.path))")
        addFolders(urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
    }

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

    func toggleStarredOnly() { state.starredOnly.toggle(); poolChanged() }

    func solo(_ id: UUID) {
        for i in state.sources.indices { state.sources[i].enabled = state.sources[i].id == id }
        poolChanged()
    }

    /// Undoes "Use Only". The "Starred Only" filter is left as it is.
    func enableAll() {
        for i in state.sources.indices { state.sources[i].enabled = true }
        poolChanged()
    }

    func requestPhotos() async -> Bool {
        if !Library.photosAuthorized { _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        if Library.photosAuthorized { rescan() }
        return Library.photosAuthorized
    }

    // MARK: Showing photos

    func next() {
        // Nothing was usable last time: look at the sources again first, then pick.
        if problem != nil { pickAfterScan = true; return rescan() }
        // Pick up files added since the last scan. This pick still uses the old list.
        if Date().timeIntervalSince(lastScan) > 600 { rescan() }
        run { gen in await self.advance(gen) }
    }

    func previous() {
        run { gen in
            var i = self.state.cursor - 1
            while i >= 0 {
                let fetch = await self.materialize(self.state.history[i])
                guard gen == self.generation else { return }
                if case .ok(let url, let thumb) = fetch {
                    self.show(url, thumb) { self.state.cursor = i }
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
        self.work?.cancel()   // stops a Photos download nobody is waiting for any more
        self.work = Task { await work(gen) }
    }

    private func advance(_ gen: Int) async {
        let pool = self.pool
        // After "previous", "next" walks forward through history, but only through photos that are
        // still in the ticked sources.
        if let i = state.forwardIndex(in: pool), case .ok(let url, let thumb) = await materialize(state.history[i]) {
            guard gen == generation else { return }
            guard self.pool.contains(state.history[i]) else { return await advance(gen) }
            if show(url, thumb, record: { state.cursor = i }) { return }
        }
        let skipPortrait = state.portrait == .skip
        var tried = Set<PhotoRef>(), portrait = 0, cloud = 0, missing = 0
        // Up to two rounds of the deck, so that every photo in the pool gets one try.
        for _ in 0..<2 * pool.count where tried.count < pool.count {
            guard gen == generation else { return }   // superseded: stop drawing from the deck
            guard let p = deck.draw(from: pool, current: state.current) else { break }
            guard tried.insert(p).inserted else { continue }
            if skipPortrait, await Task.detached(operation: { Library.isPortrait(p) }).value { portrait += 1; continue }
            switch await materialize(p) {
            case .inCloud: cloud += 1
            case .unavailable: missing += 1   // offline, deleted, not an image
            case .portrait: portrait += 1     // an asset whose size Photos did not know
            case .ok(let url, let thumb):
                guard gen == generation else { return }
                // A slow copy or download can finish after its source was unticked: pick again.
                guard self.pool.contains(p) else { log("dropped \(p.id): no longer in the ticked sources"); return await advance(gen) }
                if show(url, thumb, record: { state.push(p) }) { return }
                problem = L("Could not set the wallpaper", "无法设置壁纸")
                problemGen = gen
                schedule()
                onChange?()
                return
            }
        }
        guard gen == generation else { return }
        // Nothing usable right now: hold the current photo, say why, and try again later.
        var why: [String] = []
        if cloud > 0 { why.append(L("\(cloud) only in iCloud", "\(cloud) 张仅在 iCloud")) }
        if portrait > 0 { why.append(L("\(portrait) portrait skipped", "\(portrait) 张竖幅已跳过")) }
        if missing > 0 { why.append(L("\(missing) unavailable", "\(missing) 张不可用")) }
        let hint = portrait > 0 || (cloud > 0 && !state.allowICloud)
        problem = why.isEmpty ? nil : L("No usable photos: ", "没有可用照片：") + why.joined(separator: L(", ", "，"))
            + (hint ? L(" (see Settings → General)", "（见 设置 → 通用）") : "")
        problemGen = gen
        log("nothing usable: \(problem ?? "empty pool")")
        schedule()
        onChange?()
    }

    private func materialize(_ p: PhotoRef) async -> Fetch {
        // ponytail: one rendering, at the primary screen's pixel size; other screens scale or crop it.
        // Render per screen if mixed aspect ratios turn out to matter.
        let screen = NSScreen.screens.first
        let scale = screen?.backingScaleFactor ?? 1, frame = screen?.frame.size ?? CGSize(width: 2560, height: 1440)
        let fit = Fit(whole: !state.fill, portrait: state.portrait,
                      size: CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded()))
        return await Library.materialize(p, in: cacheDir, allowNetwork: state.allowICloud, fit: fit)   // runs off the main actor
    }

    /// The display or portrait setting changed: show the photo on screen the new way. If that fails,
    /// what is on screen stays.
    private func refit() {
        guard let p = state.current else { return }
        run { gen in
            guard case .ok(let url, let thumb) = await self.materialize(p), gen == self.generation else { return }
            self.currentURL = url
            self.thumbnail = thumb
            Wallpaper.apply(url, fill: self.state.fill, force: true)
            self.pruneCache()
            self.onChange?()
        }
    }

    /// Puts a photo on screen. `record` moves the history; it does not run if the wallpaper could
    /// not be set on any screen, so a photo that never appeared is not recorded as shown.
    @discardableResult
    private func show(_ url: URL, _ thumb: CGImage, record: () -> Void) -> Bool {
        guard Wallpaper.apply(url, fill: state.fill) else { return false }
        record()
        log("show \(state.current?.id ?? "?") via \(url.lastPathComponent)")
        currentURL = url
        thumbnail = thumb
        problem = nil
        schedule()
        pruneCache()
        onChange?()
        return true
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
            state.nextChange = nil
            return
        }
        arm(Date().addingTimeInterval(state.interval))
    }

    /// After launch: honour the deadline saved before quitting, so long intervals ("Day") survive
    /// restarts. Overdue: change once now. Otherwise wait for the remainder. No saved deadline
    /// (first run, or it was paused): one full interval.
    private func resumeTimer() {
        guard !state.paused, !pool.isEmpty else { return }
        guard let due = state.nextChange else { return schedule() }
        if due <= Date() { schedule(); next() } else { arm(due) }
    }

    private func arm(_ fire: Date) {
        timer?.invalidate()
        let t = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        nextFire = fire
        state.nextChange = fire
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
        var s = state
        s.toggleStar(p)
        // A bookmark lets the star follow the file when it is moved or renamed.
        if p.kind == .file, s.isStarred(p) { s.starBookmarks[p.id] = try? URL(fileURLWithPath: p.id).bookmarkData() }
        state = s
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

    /// Keeps only the copies of the photos in history, so the cache never exceeds 20 photos.
    private func pruneCache() { removeCache(keeping: Set(state.history.map(Library.cacheKey))) }

    func clearCache() { removeCache(keeping: Set(state.current.map { [Library.cacheKey($0)] } ?? [])) }

    /// Of several copies of one photo (it was edited in place) only the latest and the one on screen stay.
    private func removeCache(keeping keys: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)) ?? []
        let latest = Dictionary(grouping: files, by: Library.cacheKey(of:)).compactMapValues(Library.newest)
        for f in files {
            let key = Library.cacheKey(of: f)
            if !keys.contains(key) || (f != latest[key] && f.path != currentURL?.path) { try? FileManager.default.removeItem(at: f) }
        }
        refreshCacheSize()
    }

    private func refreshCacheSize() {
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        cacheBytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: Hotkeys and login item

    /// Returns the name of another Finch action that already uses this combination; then nothing changes.
    func setHotkey(_ name: String, _ key: Hotkey) -> String? {
        if let owner = state.hotkeyOwner(of: key, except: name) { return owner }
        state.hotkeys[name] = key
        return nil
    }

    private func registerHotkeys() {
        let actions: [String: () -> Void] = [
            "star": { [weak self] in self?.toggleStar(); self?.onStarHotkey?() },
            "next": { [weak self] in self?.next() },
            "previous": { [weak self] in self?.previous() },
            "pause": { [weak self] in self?.togglePause() },
        ]
        hotkeyConflicts = Hotkeys.shared.register(state.hotkeys.sorted { $0.key < $1.key }.compactMap { name, key in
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
