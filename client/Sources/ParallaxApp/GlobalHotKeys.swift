import Carbon.HIToolbox
import Foundation

/// Hotkeys that work whichever app is in front. macOS needs no permission
/// for these, unlike watching the keyboard.
final class GlobalHotKeys {
    private var keys: [EventHotKeyRef] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?

    /// Registers ⌃⌥ and `digit` (0 to 9). False if another app has it.
    @discardableResult
    func add(digit: Int, action: @escaping () -> Void) -> Bool {
        installHandler()
        let codes = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                     kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        let id = UInt32(digit)
        var key: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(codes[digit]), UInt32(controlKey | optionKey),
                                         EventHotKeyID(signature: 0x5052_4C58, id: id), GetApplicationEventTarget(), 0, &key)
        guard status == noErr, let key else { return false }
        keys.append(key)
        actions[id] = action
        return true
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // Carbon calls back on the main thread. This object lives as long as
        // the app does.
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard let context else { return noErr }
            let pressed = id.id, address = UInt(bitPattern: context)
            MainActor.assumeIsolated {
                guard let context = UnsafeRawPointer(bitPattern: address) else { return }
                Unmanaged<GlobalHotKeys>.fromOpaque(context).takeUnretainedValue().actions[pressed]?()
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}
