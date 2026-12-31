import CouchdiveCore
import Foundation
import os
import Security

/// States and errors only, never what was said or seen.
let trace = Logger(subsystem: "app.couchdive.mac", category: "couch")

struct CouchError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The person used the mouse or keyboard while it was borrowing theirs. The task waits for them, then goes on from what's on screen.
struct PersonTookOver: LocalizedError {
    let errorDescription: String? = "Waiting while you use the Mac…"
}

enum Settings {
    enum BrainKind: String, CaseIterable { case claudeCode, apiKey }

    static let models = [("claude-opus-5-6", "Opus 5.6 (smartest)"), ("claude-sonnet-5-6", "Sonnet 5.6"), ("claude-haiku-5-5", "Haiku 5.5 (cheapest)")]
    private static var defaults: UserDefaults { .standard }

    static var brain: BrainKind { BrainKind(rawValue: defaults.string(forKey: "brain") ?? "") ?? .claudeCode }
    static var model: String { defaults.string(forKey: "model") ?? models[0].0 }
    static var voiceID: String { defaults.string(forKey: "voiceID") ?? "" }
    static var speechRate: Double { defaults.object(forKey: "speechRate") as? Double ?? 1.05 }
    static var keepsListening: Bool {
        get { defaults.object(forKey: "keepsListening") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "keepsListening") }
    }
    static var shortcut: Shortcut {
        get { defaults.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "shortcut") }
    }
    static var protection: Protection {
        // Before there were levels, this was a switch.
        defaults.string(forKey: "protection").flatMap(Protection.init) ?? (defaults.object(forKey: "trustsRequests") as? Bool == false ? .high : .medium)
    }
    static var listeningLocale: Locale {
        let id = defaults.string(forKey: "listeningLocale") ?? ""
        return id.isEmpty ? Locale(identifier: Locale.preferredLanguages.first ?? "en-US") : Locale(identifier: id)
    }
}

enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.couchdive", kSecAttrAccount as String: "anthropic-api-key",
    ]

    static func read() -> String? {
        var result: CFTypeRef?
        let search = query.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String) throws {
        SecItemDelete(query as CFDictionary)
        guard !key.isEmpty else { return }
        let status = SecItemAdd(query.merging([kSecValueData as String: Data(key.utf8)]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw CouchError("The key couldn't be saved to the Keychain (error \(status)).") }
    }
}
