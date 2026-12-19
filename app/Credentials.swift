// API keys for the cloud engines. They can be saved in the macOS login Keychain (from the Settings
// page) or come from environment variables in ~/.zshrc. A complete saved set wins over the
// environment, per engine. Keys stay in memory; they're never written to files or logs.

import Foundation
import Security

/// Where an engine's key comes from.
enum KeySource: String, Codable, Sendable {
    case saved, shell, none

    var label: String {
        switch self {
        case .saved: return "saved in Settings"
        // The shell reads ~/.zshenv as well as ~/.zshrc, and either can hold the key (0.8.0).
        case .shell: return "from your shell (~/.zshrc or ~/.zshenv)"
        case .none: return "not set"
        }
    }
}

enum Credentials {
    static let doubaoAPIKey = "DOUBAO_API_KEY"
    static let doubaoResourceID = "DOUBAO_RESOURCE_ID"
    static let deepSeekAPIKey = "DEEPSEEK_API_KEY"
    static let elevenLabsAPIKey = "ELEVENLABS_API_KEY"

    /// Every variable the app reads from the user's shell; the rest of ~/.zshrc's environment is
    /// dropped as it is read (security checklist 1.3). PATH (not a secret) tells Settings whether
    /// ~/.local/bin, where the boom command goes, is on it (0.7.0).
    static let shellVariables: Set<String> = [doubaoAPIKey, doubaoResourceID, deepSeekAPIKey, elevenLabsAPIKey,
                                              Updates.offVariable, "PATH"]

    /// The engines that need a key. Both Doubao engines read the same key (0.8.0).
    static let cloudEngines: [EngineKind] = [.doubao, .cloud, .deepseek, .elevenlabs]

    /// Every variable that belongs to `engine`, including optional ones.
    static func names(_ engine: EngineKind) -> [String] {
        switch engine {
        case .doubao: return [doubaoAPIKey]
        case .cloud: return [doubaoAPIKey, doubaoResourceID]
        case .deepseek: return [deepSeekAPIKey]
        case .elevenlabs: return [elevenLabsAPIKey]
        case .say: return []
        }
    }

    /// Names Sonic Boom no longer uses (Doubao's app key + access key, before 0.4.1). Cleared from
    /// the Keychain when that engine's keys are saved or removed; never read. ~/.zshrc is not touched.
    static func retiredNames(_ engine: EngineKind) -> [String] {
        engine == .cloud ? ["DOUBAO_APP_KEY", "DOUBAO_ACCESS_KEY"] : []
    }

    static func value(_ name: String, in values: [String: String]) -> String? {
        let v = values[name]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return v.isEmpty ? nil : v
    }

    /// True if `values` hold enough to use `engine`.
    static func isComplete(_ engine: EngineKind, in values: [String: String]) -> Bool {
        switch engine {
        case .doubao, .cloud: return value(doubaoAPIKey, in: values) != nil
        case .deepseek: return value(deepSeekAPIKey, in: values) != nil
        case .elevenlabs: return value(elevenLabsAPIKey, in: values) != nil
        case .say: return true
        }
    }

    static func source(_ engine: EngineKind, saved: [String: String], shell: [String: String]) -> KeySource {
        if isComplete(engine, in: saved) { return .saved }
        if isComplete(engine, in: shell) { return .shell }
        return .none
    }

    /// The environment the engines see: the shell's, with each engine's variables replaced by its
    /// saved set when that set is complete (never a mix of the two).
    static func merge(saved: [String: String], shell: [String: String]) -> [String: String] {
        var env = shell
        for engine in cloudEngines where isComplete(engine, in: saved) {
            for name in names(engine) { env[name] = value(name, in: saved) }
        }
        return env
    }

    /// "••••1a2b": enough to recognise a key without showing it.
    static func masked(_ key: String) -> String {
        "••••" + String(key.suffix(4))
    }
}

/// Where saved keys live. The app uses the Keychain; tests can use memory.
protocol SecretStore: Sendable {
    func load() throws -> [String: String]
    /// Replaces everything saved; an empty dictionary deletes the item.
    func save(_ values: [String: String]) throws
}

struct KeychainError: Error, CustomStringConvertible {
    let status: OSStatus

    var description: String {
        switch status {
        case errSecUserCanceled, errSecAuthFailed: return "Keychain access was not allowed"
        case errSecInteractionNotAllowed: return "the Keychain is locked"
        default:
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "error"
            return "Keychain: \(message) (\(status))"
        }
    }
}

/// All keys in one generic-password item (service "Sonic Boom", account "api-keys"), so macOS asks
/// at most once when a new build first reads them.
struct KeychainStore: SecretStore {
    let service: String
    let account = "api-keys"

    /// "Sonic Boom" normally; a custom SONIC_BOOM_HOME (tests) gets its own item.
    init(home: SonicBoomHome) {
        let standard = SonicBoomHome(environment: [:]).root.path
        service = home.root.path == standard ? "Sonic Boom" : "Sonic Boom (\(home.root.path))"
    }

    init(service: String) { self.service = service }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func load() throws -> [String: String] {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    func save(_ values: [String: String]) throws {
        if values.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = try JSONEncoder().encode(values)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = service
            add[kSecAttrDescription as String] = "Sonic Boom API keys"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
