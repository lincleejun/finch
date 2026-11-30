import AppKit
import FinchCore

private final class ActionItem: NSMenuItem {
    private var handler: () -> Void = {}

    convenience init(_ title: String, checked: Bool = false, enabled: Bool = true, hotkey: Hotkey? = nil,
                     key: String = "", _ handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        self.handler = handler
        state = checked ? .on : .off
        isEnabled = enabled
        if let hotkey, !hotkey.key.isEmpty {
            keyEquivalent = hotkey.key
            keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: hotkey.modifiers)
        }
    }

    @objc private func fire() { handler() }
}

/// The whole UI except Settings: one native menu, rebuilt each time it opens.
@MainActor
final class MenuController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let c: Coordinator
    private let openSettings: () -> Void
    private var flash: String?   // symbol shown for a moment instead of the usual one

    init(_ coordinator: Coordinator, openSettings: @escaping () -> Void) {
        c = coordinator
        self.openSettings = openSettings
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        refreshIcon()
    }

    /// The star shortcut changes nothing else on screen, so the icon shows the new state for a second.
    /// The menu bar mark, matching the app icon: a framed view with a sun and a line of hills.
    private static let glyph: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let frame = NSBezierPath(roundedRect: NSRect(x: 1.75, y: 2.75, width: 14.5, height: 12.5), xRadius: 3, yRadius: 3)
            frame.lineWidth = 1.5
            frame.stroke()
            NSBezierPath(ovalIn: NSRect(x: 10, y: 9.5, width: 3.5, height: 3.5)).fill()
            let hills = NSBezierPath()
            hills.move(to: NSPoint(x: 2.5, y: 3.5))
            hills.line(to: NSPoint(x: 2.5, y: 7.5))
            hills.curve(to: NSPoint(x: 15.5, y: 6.5), controlPoint1: NSPoint(x: 7, y: 11), controlPoint2: NSPoint(x: 10.5, y: 4))
            hills.line(to: NSPoint(x: 15.5, y: 3.5))
            hills.close()
            hills.fill()
            return true
        }
        image.accessibilityDescription = "Finch"
        return image
    }()

    func flashStar() {
        guard let p = c.state.current else { return }
        flash = c.state.isStarred(p) ? "star.fill" : "star.slash"
        refreshIcon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.flash = nil; self?.refreshIcon() }
        }
    }

    /// Dimmed while paused.
    func refreshIcon() {
        let image = flash.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: "Finch") } ?? Self.glyph
        image.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = c.state.paused
    }

    /// Finder → right-click a folder → Services → "Add to Finch Wallpapers". The service is declared
    /// in the Info.plist that scripts/bundle.sh writes; this object is NSApp.servicesProvider.
    @objc func addToFinch(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        c.open((pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? [])
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = c.state
        let current = s.current
        let hasPool = !c.pool.isEmpty

        if s.sources.isEmpty {
            menu.addItem(ActionItem(L("Add a folder of photos to begin", "添加一个照片目录即可开始"), enabled: false) {})
        } else {
            let header = NSMenuItem()
            header.view = headerView(current: current, hasPool: hasPool)
            menu.addItem(header)
        }
        menu.addItem(.separator())

        let starred = current.map(s.isStarred) ?? false
        menu.addItem(ActionItem(starred ? L("★ Unstar", "★ 取消标星") : L("☆ Star", "☆ 标星"),
                                enabled: current != nil, hotkey: s.hotkeys["star"]) { [c] in c.toggleStar() })
        menu.addItem(ActionItem(L("Next", "下一张"), enabled: hasPool, hotkey: s.hotkeys["next"]) { [c] in c.next() })
        menu.addItem(ActionItem(L("Previous", "上一张"), enabled: c.canGoBack, hotkey: s.hotkeys["previous"]) { [c] in c.previous() })
        menu.addItem(ActionItem(current?.kind == .asset ? L("Show in Photos", "在“照片”中显示") : L("Show in Finder", "在访达中显示"),
                                enabled: current != nil) { [c] in c.reveal() })
        menu.addItem(.separator())

        menu.addItem(ActionItem(s.paused ? L("Resume Rotation", "继续自动切换") : L("Pause Rotation", "暂停自动切换"),
                                hotkey: s.hotkeys["pause"]) { [c] in c.togglePause() })
        let intervalItem = NSMenuItem(title: L("Change Every", "切换间隔"), action: nil, keyEquivalent: "")
        let intervals = NSMenu()
        intervals.autoenablesItems = false
        for seconds in Coordinator.intervals {
            intervals.addItem(ActionItem(Self.intervalTitle(seconds), checked: s.interval == seconds) { [c] in c.setInterval(seconds) })
        }
        intervalItem.submenu = intervals
        menu.addItem(intervalItem)
        menu.addItem(.separator())

        // Sources sit in the main menu; past 12 they move into a submenu.
        var sourceItems: [NSMenuItem] = []
        var soloItems: [NSMenuItem] = []
        soloItems.append(ActionItem(L("All Sources", "全部来源")) { [c] in c.enableAll() })
        soloItems.append(.separator())
        for source in s.sources {
            let item = ActionItem(title(for: source), checked: source.enabled) { [c] in c.toggle(source.id) }
            if c.status[source.id] == .ok { item.badge = NSMenuItemBadge(count: c.index[source.id]?.count ?? 0) }
            sourceItems.append(item)
            soloItems.append(ActionItem(title(for: source)) { [c] in c.solo(source.id) })
        }
        if sourceItems.count > 12 {
            let all = NSMenuItem(title: L("Sources", "来源"), action: nil, keyEquivalent: "")
            all.submenu = Self.submenu(sourceItems)
            menu.addItem(all)
        } else {
            sourceItems.forEach(menu.addItem)
        }
        if sourceItems.count > 1 {
            let solo = NSMenuItem(title: L("Use Only", "只用这一个"), action: nil, keyEquivalent: "")
            solo.submenu = Self.submenu(soloItems)
            menu.addItem(solo)
        }
        // A filter on the ticked sources, not a source of its own.
        let starItem = ActionItem(L("★ Starred Only", "★ 只看已标星"), checked: s.starredOnly) { [c] in c.toggleStarredOnly() }
        starItem.badge = NSMenuItemBadge(count: c.ticked.intersection(s.starred).count)
        menu.addItem(starItem)
        menu.addItem(.separator())

        menu.addItem(ActionItem(L("Add Folders…", "添加目录…")) { [c] in
            if let urls = Self.chooseFolders() { c.addFolders(urls) }
        })
        menu.addItem(ActionItem(L("Settings…", "设置…"), key: ",") { [openSettings] in openSettings() })
        menu.addItem(ActionItem(L("Quit Finch", "退出 Finch"), key: "q") { NSApp.terminate(nil) })
    }

    static func chooseFolders() -> [URL]? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("Add", "添加")
        return panel.runModal() == .OK ? panel.urls : nil
    }

    private static func submenu(_ items: [NSMenuItem]) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        items.forEach(m.addItem)
        return m
    }

    private func title(for source: Source) -> String {
        let name = source.kind == .album ? L("Photos · ", "照片 · ") + source.name : source.name
        switch c.status[source.id] {
        case .offline: return name + L(" (offline)", "（离线）")
        case .denied: return name + L(" (no permission)", "（无权限）")
        case .deleted: return name + L(" (album deleted)", "（相册已删除）")
        default: return name
        }
    }

    static func intervalTitle(_ seconds: TimeInterval) -> String {
        if seconds >= 86400 { return L("Day", "每天") }
        let minutes = Int(seconds / 60)
        return L("\(minutes) min", "\(minutes) 分钟")
    }

    private func statusLine(hasPool: Bool) -> String {
        if let problem = c.problem { return problem }
        if !hasPool, c.state.starredOnly, !c.ticked.isEmpty {
            return L("No starred photos in the ticked sources", "所选来源中没有已标星的照片")
        }
        if c.state.paused { return L("Paused", "已暂停") }
        guard hasPool, let fire = c.nextFire else { return L("No available photos", "没有可用来源") }
        let minutes = max(1, Int((fire.timeIntervalSinceNow / 60).rounded(.up)))
        if minutes >= 120 { return L("Next change in \(minutes / 60) h", "\(minutes / 60) 小时后切换") }
        return L("Next change in \(minutes) min", "\(minutes) 分钟后切换")
    }

    private func headerView(current: PhotoRef?, hasPool: Bool) -> NSView {
        let status = statusLine(hasPool: hasPool), small = NSFont.menuFont(ofSize: 11)
        // An explanation too long for one line wraps onto up to three.
        let extra: CGFloat = (status as NSString).size(withAttributes: [.font: small]).width > 164 ? 28 : 0
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 70 + extra))
        let thumb = NSImageView(frame: NSRect(x: 14, y: 8 + extra, width: 96, height: 54))
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 4
        thumb.layer?.masksToBounds = true
        thumb.image = c.thumbnail.map { NSImage(cgImage: $0, size: .zero) }
        view.addSubview(thumb)

        let lines: [(String, NSFont, NSColor)] = [
            (current.map(Library.displayName) ?? L("No photo yet", "还没有照片"), .menuFont(ofSize: 13), .labelColor),
            (current.map(c.sourceName) ?? "", small, .secondaryLabelColor),
            (status, small, .secondaryLabelColor),
        ]
        for (i, line) in lines.enumerated() {
            let wraps = i == 2 && extra > 0
            let label = wraps ? NSTextField(wrappingLabelWithString: line.0) : NSTextField(labelWithString: line.0)
            label.font = line.1
            label.textColor = line.2
            if !wraps { label.lineBreakMode = .byTruncatingMiddle }
            label.frame = wraps ? NSRect(x: 120, y: 8, width: 168, height: 17 + extra)
                : NSRect(x: 120, y: 44 - CGFloat(i) * 18 + extra, width: 168, height: 17)
            view.addSubview(label)
        }
        return view
    }
}
