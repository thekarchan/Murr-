import AppKit
import Carbon

@MainActor
final class GlobalShortcuts {
    private var registrations: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private let invoke: (ShortcutAction) -> Void

    init(invoke: @escaping (ShortcutAction) -> Void) {
        self.invoke = invoke
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == 0x4D555252, let action = ShortcutAction(rawValue: Int(id.id)) else {
                return OSStatus(eventNotHandledErr)
            }
            let shortcuts = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { shortcuts.invoke(action) }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(_ preferences: Preferences) -> Set<ShortcutAction> {
        unregisterAll()
        guard handler != nil else { return Set(ShortcutAction.allCases) }
        var failures = Set<ShortcutAction>()
        for action in ShortcutAction.allCases {
            let key = preferences.hotKey(action)
            var reference: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x4D555252, id: UInt32(action.rawValue))
            let status = RegisterEventHotKey(key.code, key.modifiers, id, GetApplicationEventTarget(), 0, &reference)
            if status == noErr, let reference {
                registrations.append(reference)
            } else {
                if let reference { UnregisterEventHotKey(reference) }
                failures.insert(action)
            }
        }
        return failures
    }

    func invalidate() {
        unregisterAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func unregisterAll() {
        for reference in registrations { UnregisterEventHotKey(reference) }
        registrations.removeAll()
    }

    isolated deinit { invalidate() }
}
