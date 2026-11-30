import AppKit
import Carbon.HIToolbox
import FinchCore

/// Global hotkeys through Carbon's RegisterEventHotKey: no Accessibility permission needed.
@MainActor
final class Hotkeys {
    static let shared = Hotkeys()
    private var refs: [EventHotKeyRef] = []
    private var handlers: [UInt32: () -> Void] = [:]
    private var installed = false

    /// Replaces all registrations. Returns the names that could not be registered
    /// (usually because another app already owns that key combination).
    func register(_ keys: [(name: String, key: Hotkey, action: () -> Void)]) -> Set<String> {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        handlers = [:]
        installHandler()
        var failed = Set<String>()
        for (i, entry) in keys.enumerated() {
            let flags = NSEvent.ModifierFlags(rawValue: entry.key.modifiers)
            var mods: UInt32 = 0
            if flags.contains(.command) { mods |= UInt32(cmdKey) }
            if flags.contains(.option) { mods |= UInt32(optionKey) }
            if flags.contains(.control) { mods |= UInt32(controlKey) }
            if flags.contains(.shift) { mods |= UInt32(shiftKey) }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x464E_4348 /* FNCH */, id: UInt32(i + 1))
            if RegisterEventHotKey(entry.key.keyCode, mods, id, GetEventDispatcherTarget(), 0, &ref) == noErr, let ref {
                refs.append(ref)
                handlers[id.id] = entry.action
            } else {
                failed.insert(entry.name)
            }
        }
        return failed
    }

    fileprivate func fire(_ id: UInt32) { handlers[id]?() }

    private func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let n = id.id
            DispatchQueue.main.async { MainActor.assumeIsolated { Hotkeys.shared.fire(n) } }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
