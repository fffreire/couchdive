import Carbon.HIToolbox
import CouchdiveCore

/// One key with modifiers, everywhere: one callback when it goes down, one when it comes up. macOS does the watching.
@MainActor
final class HotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let onPress: () -> Void
    private let onRelease: () -> Void

    /// nil when another app already owns the shortcut.
    init?(_ shortcut: Shortcut, onPress: @escaping () -> Void, onRelease: @escaping () -> Void) {
        self.onPress = onPress
        self.onRelease = onRelease
        guard let key = shortcut.keys.first else { return nil }
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let callback: EventHandlerUPP = { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let isPress = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated {
                let hotKey = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
                isPress ? hotKey.onPress() : hotKey.onRelease()
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let masks: [KeyCombo.Modifier: Int] = [.command: cmdKey, .shift: shiftKey, .option: optionKey, .control: controlKey]
        let modifiers = shortcut.modifiers.reduce(0) { $0 | (masks[$1] ?? 0) }
        let id = EventHotKeyID(signature: 0x434F_5543, id: 1)
        guard RegisterEventHotKey(UInt32(key.code), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &reference) == noErr else {
            stop()
            return nil
        }
    }

    func stop() {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
        reference = nil
        handler = nil
    }
}
