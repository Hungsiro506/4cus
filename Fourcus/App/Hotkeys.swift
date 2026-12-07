import Carbon.HIToolbox
import Foundation

/** Registers system-wide hotkeys and dispatches them to closures. */
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var installed = false
    private let signature: OSType = 0x34435553

    /** Registers a hotkey. The handler runs on the main thread. */
    func register(id: UInt32, keyCode: Int, modifiers: Int, handler: @escaping () -> Void) {
        installHandlerIfNeeded()
        if let existing = references[id] {
            UnregisterEventHotKey(existing)
        }
        handlers[id] = handler
        var reference: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &reference)
        if status == noErr, let reference {
            references[id] = reference
        }
    }

    /** Runs the handler bound to a hotkey id. */
    fileprivate func fire(_ id: UInt32) {
        DispatchQueue.main.async { [weak self] in
            self?.handlers[id]?()
        }
    }

    private func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if status == noErr {
                    HotkeyCenter.shared.fire(hotKeyID.id)
                }
                return noErr
            },
            1,
            &spec,
            nil,
            nil
        )
    }
}

enum HotkeyID {
    static let capture: UInt32 = 1
    static let today: UInt32 = 2
}
