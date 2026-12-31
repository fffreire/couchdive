import AppKit
import CouchdiveCore

/// Two plain keys pressed together, everywhere. macOS has no shortcut like that, so this watches key presses itself.
/// It remembers no typing. It has its own thread, because every key press on the Mac waits for its answer.
final class ChordTap: @unchecked Sendable {
    private static let replayed: Int64 = 1 << 40
    private var detector: ChordDetector
    private var held: CGEvent?
    private var timer: Timer?
    private var port: CFMachPort?
    private var loop: CFRunLoop?
    private let tag: Int64
    private let onPress: @MainActor () -> Void
    private let onRelease: @MainActor () -> Void

    /// nil without the Accessibility permission. Only events carrying `tag` count; a real keyboard's carry 0.
    init?(keys: Set<UInt16>, tag: Int64 = 0, onPress: @escaping @MainActor () -> Void, onRelease: @escaping @MainActor () -> Void) {
        detector = ChordDetector(keys: keys)
        self.tag = tag
        self.onPress = onPress
        self.onRelease = onRelease
        guard AXIsProcessTrusted() else { return nil }
        let callback: CGEventTapCallBack = { proxy, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            return Unmanaged<ChordTap>.fromOpaque(context).takeUnretainedValue().handle(type, event, proxy)
        }
        let types = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: types,
                                 callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port else { return nil }
        loop = nil
        let ready = DispatchSemaphore(value: 0)
        // The thread keeps this object alive until `stop`.
        let thread = Thread { [self] in
            loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            ready.signal()
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    func stop() {
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [self] in
            deliverHeld()
            if let port { CFMachPortInvalidate(port) }
            CFRunLoopStop(loop)
        }
        CFRunLoopWakeUp(loop)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent, _ proxy: CGEventTapProxy) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            deliverHeld()
            if detector.reset() { report(onRelease) }
            // Without the permission, holding on to the keyboard could freeze it.
            if let port, AXIsProcessTrusted() { CGEvent.tapEnable(tap: port, enable: true) }
            return pass
        }
        guard event.getIntegerValueField(.eventSourceUserData) == tag else { return pass }
        let verdict = detector.handle(key: UInt16(event.getIntegerValueField(.keyboardEventKeycode)), isDown: type == .keyDown,
                                      isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                                      hasModifiers: !event.flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift]),
                                      at: ProcessInfo.processInfo.systemUptime)
        switch verdict {
        case .pass: return pass
        case .hold:
            held = event.copy()
            timer = Timer.scheduledTimer(withTimeInterval: ChordDetector.window, repeats: false) { [weak self] _ in self?.deliverHeld() }
        case .passBoth:
            timer?.invalidate()
            held?.tapPostEvent(proxy)
            held = nil
            return pass
        case .press:
            timer?.invalidate()
            held = nil
            report(onPress)
        case .release: report(onRelease)
        case .swallow: break
        }
        return nil
    }

    /// Types the key that was kept back. It comes through here again, so it's marked to be let through.
    private func deliverHeld() {
        timer?.invalidate()
        guard detector.giveUp(at: ProcessInfo.processInfo.systemUptime), let held else { return }
        self.held = nil
        held.setIntegerValueField(.eventSourceUserData, value: tag | Self.replayed)
        held.post(tap: .cgSessionEventTap)
    }

    private func report(_ callback: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { callback() } }
    }
}
