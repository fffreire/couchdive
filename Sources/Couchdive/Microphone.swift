import AppKit
import CoreAudio

/// Tells whether another app is recording, so hands-free listening never overhears a call or dictation.
@MainActor
enum Microphone {
    private static var checkedAt = Date.distantPast
    private static var lastSeen: String?

    /// The name of the app that is recording, if any.
    static var otherApp: String? {
        if Date().timeIntervalSince(checkedAt) > 1 {
            checkedAt = Date()
            lastSeen = recordingApps().first(where: isCallOrDictation).map(name)
        }
        return lastSeen
    }

    private static func name(_ bundleID: String) -> String {
        // Browsers and chat apps record from a helper: com.google.Chrome.helper belongs to Chrome.
        let main = bundleID.components(separatedBy: ".helper")[0]
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: main) else { return "another app" }
        return FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Siri and other system services may keep the microphone open all day.
    private static func isCallOrDictation(_ bundleID: String) -> Bool {
        if bundleID == Bundle.main.bundleIdentifier { return false }
        return !bundleID.hasPrefix("com.apple.") || ["com.apple.FaceTime", "com.apple.avconferenced", "com.apple.WebKit.GPU"].contains(bundleID)
    }

    private static func recordingApps() -> [String] {
        guard #available(macOS 14.2, *) else { return [] }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var list = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &processes) == noErr else { return [] }
        return processes.compactMap { process in
            var isRecording: UInt32 = 0, flagSize = UInt32(MemoryLayout<UInt32>.size)
            var flag = address(kAudioProcessPropertyIsRunningInput)
            guard AudioObjectGetPropertyData(process, &flag, 0, nil, &flagSize, &isRecording) == noErr, isRecording == 1 else { return nil }
            var name: Unmanaged<CFString>?, nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var bundle = address(kAudioProcessPropertyBundleID)
            guard AudioObjectGetPropertyData(process, &bundle, 0, nil, &nameSize, &name) == noErr else { return nil }
            return name?.takeRetainedValue() as String?
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}
