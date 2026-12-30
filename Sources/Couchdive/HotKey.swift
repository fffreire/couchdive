import Carbon.HIToolbox

/// Control+Option+Space, everywhere: one callback when it goes down, one when it comes up.
@MainActor
final class HotKey {
    private var reference: EventHotKeyRef?
    private let onPress: () -> Void
    private let onRelease: () -> Void

    /// nil when another app already owns the shortcut.
    init?(onPress: @escaping () -> Void, onRelease: @escaping () -> Void) {
        self.onPress = onPress
        self.onRelease = onRelease
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let handler: EventHandlerUPP = { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let isPress = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated {
                let hotKey = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
                isPress ? hotKey.onPress() : hotKey.onRelease()
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), handler, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: 0x434F_5543, id: 1)
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &reference)
        guard status == noErr else { return nil }
    }
}
