import AppKit
import Carbon.HIToolbox

/// System-wide shortcuts. Carbon hot keys are the public way that asks for no permission (an `NSEvent` global
/// monitor needs Accessibility).
// ponytail: fixed combinations, all with ⌃⌥⌘; add a recorder in Settings if one of them clashes with another app.
enum Hotkeys {
    static let all: [(id: UInt32, key: Int, letter: String, name: String)] = [
        (1, kVK_ANSI_S, "S", "menu.screenshot"), (2, kVK_ANSI_R, "R", "menu.record_video"),
        (3, kVK_ANSI_M, "M", "menu.requests_logs"), (4, kVK_ANSI_P, "P", "menu.toggle_panel"),
        (5, kVK_ANSI_B, "B", "menu.mark"),
    ]
    static var enabled: Bool { UserDefaults.standard.object(forKey: "shortcuts.enabled") as? Bool ?? true }
    /// Called on the main thread with the id of the shortcut pressed.
    nonisolated(unsafe) static var action: (UInt32) -> Void = { _ in }
    nonisolated(unsafe) private static var registered: [EventHotKeyRef] = []
    /// How many of the shortcuts the system accepted; fewer than `all.count` when another app holds one.
    static var active: Int { registered.count }
    nonisolated(unsafe) private static var handler: EventHandlerRef?

    /// Registers or releases the shortcuts. Returns how many the system accepted (another app may hold one).
    @discardableResult
    static func apply() -> Int {
        for reference in registered { UnregisterEventHotKey(reference) }
        registered = []
        guard enabled else { return 0 }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, _ in
                    var pressed = EventHotKeyID()
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                        MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                    let id = pressed.id
                    DispatchQueue.main.async { Hotkeys.action(id) }
                    return noErr
                }, 1, &spec, nil, &handler)
        }
        for key in all {
            var reference: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x534D_4352, id: key.id)  // "SMCR"
            let modifiers = UInt32(controlKey | optionKey | cmdKey)
            if RegisterEventHotKey(UInt32(key.key), modifiers, id, GetApplicationEventTarget(), 0, &reference) == noErr, let reference {
                registered.append(reference)
            }
        }
        return registered.count
    }
}
