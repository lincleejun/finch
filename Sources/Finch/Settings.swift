import AppKit
import FinchCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var c: Coordinator

    var body: some View {
        TabView {
            SourcesTab(c: c).tabItem { Label(L("Sources", "来源"), systemImage: "folder") }
            GeneralTab(c: c).tabItem { Label(L("General", "通用"), systemImage: "gearshape") }
        }
        .frame(width: 580, height: 460)
    }
}

private struct SourcesTab: View {
    @ObservedObject var c: Coordinator
    @State private var albums: [(id: String, name: String, count: Int)] = []
    @State private var pickingAlbum = false
    @State private var photosDenied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            List {
                ForEach($c.state.sources) { $source in
                    HStack {
                        Toggle("", isOn: $source.enabled).labelsHidden()
                        VStack(alignment: .leading, spacing: 2) {
                            TextField(L("Name", "名称"), text: $source.name).textFieldStyle(.plain)
                            Text(source.kind == .folder ? (source.path ?? "") : L("Photos album", "照片相册"))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text(statusText(source)).font(.caption).foregroundStyle(.secondary)
                        Button { c.remove(source.id) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help(L("Remove", "移除"))
                    }
                }
            }
            HStack {
                Button(L("Add Folders…", "添加目录…")) {
                    if let urls = MenuController.chooseFolders() { c.addFolders(urls) }
                }
                Button(L("Add Photos Album…", "添加照片相册…")) {
                    Task {
                        guard await c.requestPhotos() else { photosDenied = true; return }
                        albums = await Task.detached { Library.albums() }.value
                        pickingAlbum = true
                    }
                }
                Spacer()
                Button(L("Rescan", "重新扫描")) { c.rescan() }
            }
            Text(L("Removing a source never deletes photos. Starred photos stay starred.",
                   "移除来源不会删除任何照片，已标星的照片仍然保留。"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .sheet(isPresented: $pickingAlbum) {
            VStack(alignment: .leading) {
                Text(L("Choose an album", "选择相册")).font(.headline)
                List(albums, id: \.id) { album in
                    Button { c.addAlbum(id: album.id, name: album.name); pickingAlbum = false } label: {
                        HStack { Text(album.name); Spacer(); Text("\(album.count)").foregroundStyle(.secondary) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                HStack { Spacer(); Button(L("Cancel", "取消")) { pickingAlbum = false } }
            }
            .padding().frame(width: 360, height: 400)
        }
        .alert(L("Finch has no access to Photos", "Finch 没有“照片”的访问权限"), isPresented: $photosDenied) {
            Button(L("OK", "好")) {}
        } message: {
            Text(L("Allow it in System Settings → Privacy & Security → Photos.",
                   "请在 系统设置 → 隐私与安全性 → 照片 中允许。"))
        }
    }

    private func statusText(_ source: Source) -> String {
        switch c.status[source.id] {
        case .ok: return L("\(c.index[source.id]?.count ?? 0) photos", "\(c.index[source.id]?.count ?? 0) 张")
        case .offline: return L("Offline", "离线")
        case .denied: return L("No permission", "无权限")
        case .deleted: return L("Album deleted", "相册已删除")
        case nil: return L("Scanning…", "扫描中…")
        }
    }
}

private struct GeneralTab: View {
    @ObservedObject var c: Coordinator

    var body: some View {
        Form {
            Toggle(L("Launch at login", "登录时启动"), isOn: Binding(get: { c.launchAtLogin }, set: { c.launchAtLogin = $0 }))
            Picker(L("Display", "显示方式"), selection: $c.state.fill) {
                Text(L("Fill screen", "填满")).tag(true)
                Text(L("Show whole photo, blurred background", "完整显示，背景模糊")).tag(false)
            }
            Picker(L("Portrait photos", "竖幅照片"), selection: $c.state.portrait) {
                Text(L("Fit with blurred background", "完整显示，背景模糊")).tag(PortraitMode.blur)
                Text(L("Skip", "跳过")).tag(PortraitMode.skip)
                Text(L("Crop to fill", "裁剪填满")).tag(PortraitMode.crop)
            }
            Toggle(L("Download photos stored only in iCloud", "下载仅存于 iCloud 的照片"), isOn: $c.state.allowICloud)

            Section(L("Global shortcuts", "全局快捷键")) {
                ForEach(hotkeyTitles, id: \.name) { HotkeyRow(title: $0.title, name: $0.name, c: c) }
            }
            Section(L("Cache", "缓存")) {
                LabeledContent(ByteCountFormatter.string(fromByteCount: Int64(c.cacheBytes), countStyle: .file)) {
                    Button(L("Clear Cache", "清理缓存")) { c.clearCache() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private let hotkeyTitles: [(name: String, title: String)] = [
    ("star", L("Star", "标星")), ("next", L("Next", "下一张")),
    ("previous", L("Previous", "上一张")), ("pause", L("Pause / resume", "暂停 / 继续")),
]

/// Click, then press a key combination. Esc cancels.
private struct HotkeyRow: View {
    let title: String
    let name: String
    @ObservedObject var c: Coordinator
    @State private var monitor: Any?
    @State private var clash: String?   // title of the Finch action that already has the combination

    var body: some View {
        LabeledContent(title) {
            HStack {
                if let clash {
                    Text(L("Already used by “\(clash)”", "已被“\(clash)”使用")).font(.caption).foregroundStyle(.red)
                } else if c.hotkeyConflicts.contains(name) {
                    Text(L("In use by another app", "已被其他应用占用")).font(.caption).foregroundStyle(.red)
                }
                Button(monitor != nil ? L("Press keys…", "请按键…") : (c.state.hotkeys[name]?.display ?? L("Not set", "未设置"))) {
                    monitor == nil ? start() : stop()
                }
                if c.state.hotkeys[name] != nil {
                    Button { c.state.hotkeys[name] = nil; clash = nil } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).help(L("Clear", "清除"))
                }
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        clash = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53 { stop(); return nil }                          // Esc
            guard !mods.subtracting(.shift).isEmpty else { return nil }             // needs ⌘, ⌥ or ⌃
            let key = Hotkey(keyCode: UInt32(event.keyCode), modifiers: mods.rawValue,
                             key: event.charactersIgnoringModifiers?.lowercased() ?? "")
            clash = c.setHotkey(name, key).map { owner in hotkeyTitles.first { $0.name == owner }?.title ?? owner }
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
