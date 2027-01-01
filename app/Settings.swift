// Settings kept in ~/.sonic-boom/settings.json (not macOS preferences), plus the one-time move of
// 0.2.0's files out of ~/Library.

import Foundation

struct Settings: Codable, Equatable, Sendable {
    /// New settings start on the macOS voice, which works with no key; existing files keep what
    /// they saved (0.8.0, from the Mac mini run: a cloud default made a fresh install look broken).
    var engine: String = EngineKind.say.rawValue
    /// Voice id per engine; blank or missing means the engine's default.
    var voices: [String: String] = [:]
    /// Voice IDs saved in Settings ▸ Voices, per cloud engine, in the order they were added (0.4.0).
    var savedVoices: [String: [String]] = [:]
    /// Names for saved voices, per engine, by voice ID (0.9.0). Not secret; IDs are what's sent.
    var voiceNames: [String: [String: String]] = [:]
    /// Saved ElevenLabs voices known to work: ElevenLabs found them, or they have spoken (0.10.1).
    var checkedVoices: [String] = []
    /// The ElevenLabs model chosen in Settings (0.9.0).
    var elevenLabsModel: String = ElevenLabsModel.standard.rawValue
    var muted = false
    /// Compact and Pin: just the text box, pinned above other apps, on every Space and over
    /// full-screen apps.
    var compact = false
    /// NSWindow frame strings ("x y w h"), saved by the app: the full window and the compact one.
    var windowFrame: String?
    var compactFrame: String?
    /// Check GitHub for a newer release once a day (0.5.1). SONIC_BOOM_NO_UPDATE_CHECK=1 also turns it off.
    var checkForUpdates = true
    /// The first-launch "Install the boom command?" question was answered (either way) (0.7.0).
    var boomPromptAnswered = false
    /// Settings ▸ General (0.12.1): the longest message read aloud, how many may speak at once, and
    /// whether a failed cloud voice is replaced by the macOS voice.
    var maxCharacters = SpeakingLimits.standardLength
    var maxTogether = SpeakingLimits.mostTogether
    var cloudFallback = true

    init() {}

    /// What's in settings.json, for `boom`, which must not touch the file.
    static func saved(at url: URL) -> Settings {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    // Missing keys fall back to defaults, so hand-edited or older files still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? engine
        voices = try c.decodeIfPresent([String: String].self, forKey: .voices) ?? voices
        savedVoices = try c.decodeIfPresent([String: [String]].self, forKey: .savedVoices) ?? savedVoices
        voiceNames = try c.decodeIfPresent([String: [String: String]].self, forKey: .voiceNames) ?? voiceNames
        checkedVoices = try c.decodeIfPresent([String].self, forKey: .checkedVoices) ?? checkedVoices
        elevenLabsModel = try c.decodeIfPresent(String.self, forKey: .elevenLabsModel) ?? elevenLabsModel
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? muted
        windowFrame = try c.decodeIfPresent(String.self, forKey: .windowFrame)
        compactFrame = try c.decodeIfPresent(String.self, forKey: .compactFrame)
        checkForUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkForUpdates) ?? checkForUpdates
        boomPromptAnswered = try c.decodeIfPresent(Bool.self, forKey: .boomPromptAnswered) ?? boomPromptAnswered
        maxCharacters = SpeakingLimits.length(try c.decodeIfPresent(Int.self, forKey: .maxCharacters))
        maxTogether = SpeakingLimits.together(try c.decodeIfPresent(Int.self, forKey: .maxTogether))
        cloudFallback = try c.decodeIfPresent(Bool.self, forKey: .cloudFallback) ?? cloudFallback
        // 0.3.4 saved "keepOnTop"; Compact and Pin replaced it.
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        compact = try c.decodeIfPresent(Bool.self, forKey: .compact)
            ?? legacy.decodeIfPresent(Bool.self, forKey: .keepOnTop) ?? compact
    }

    private enum LegacyKeys: String, CodingKey { case keepOnTop }
}

/// What Settings ▸ General allows (0.12.1). The defaults are what was fixed before.
enum SpeakingLimits {
    static let standardLength = 800
    /// Any length, up to the most any provider takes (ElevenLabs Flash).
    static let lengths = 1...40_000
    /// Every provider with a published limit takes this much. DeepSeek is the tightest: 10,000
    /// characters, a Chinese one counted as two. Past a provider's limit, its voice fails.
    static let safeLength = 5000
    /// Never more than 10, so a runaway script can't start dozens of voices.
    static let mostTogether = 10

    static func length(_ value: Int?) -> Int { min(max(value ?? standardLength, lengths.lowerBound), lengths.upperBound) }
    /// The length someone typed ("1,500"), or nil if it isn't one.
    static func length(typed: String) -> Int? {
        let digits = typed.filter { !$0.isWhitespace && !",.'’".contains($0) }
        guard digits.allSatisfy(\.isASCII), let value = Int(digits), lengths.contains(value) else { return nil }
        return value
    }
    static func together(_ value: Int?) -> Int { min(max(value ?? mostTogether, 1), mostTogether) }

    /// Why a message was refused: `count` others are speaking, and that's the most allowed.
    static func full(_ count: Int) -> String {
        count == 1 ? "Someone else is already speaking" : "\(count) others are already speaking"
    }
}

/// Names shown for voices instead of their IDs (0.9.0): built-in ones from the code, saved ones
/// from settings.json (typed in Settings, or looked up from ElevenLabs).
enum VoiceNames {
    static let maxLength = 40

    /// A name as stored: trimmed, single-line, capped; nil when blank.
    static func cleaned(_ name: String) -> String? {
        let flat = name.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return flat.isEmpty ? nil : String(flat.prefix(maxLength))
    }

    /// Names for known engines' saved voices only; blank names dropped.
    static func cleaned(_ names: [String: [String: String]], saved: [String: [String]]) -> [String: [String: String]] {
        names.reduce(into: [:]) { result, entry in
            guard EngineKind(rawValue: entry.key) != nil else { return }
            let ids = Set(saved[entry.key] ?? [])
            let kept = entry.value.reduce(into: [String: String]()) { r, pair in
                if ids.contains(pair.key), let name = cleaned(pair.value) { r[pair.key] = name }
            }
            if !kept.isEmpty { result[entry.key] = kept }
        }
    }

    /// The ID a typed voice stands for: an ID as is, or the ID of the one voice with that name
    /// (ignoring case). `named` maps ID to name.
    static func resolve(_ typed: String, named: [String: String]) -> String {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if named[text] != nil { return text }
        let matches = named.filter { $0.value.compare(text, options: .caseInsensitive) == .orderedSame }
        return matches.count == 1 ? matches.first!.key : text
    }
}

/// Rules for the saved voice lists (Settings ▸ Voices) and the voice in use.
enum SavedVoices {
    /// What settings.json keeps as an engine's voice in use: nothing for a blank field or the
    /// engine's default, which the window fills in by itself, so the file holds only real choices.
    static func stored(_ voice: String, for engine: EngineKind) -> String? {
        let id = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty || id == engine.defaultVoice ? nil : id
    }

    /// The voices in use without unknown engines or stored defaults (written by 0.4.0 test builds).
    static func cleanedInUse(_ voices: [String: String]) -> [String: String] {
        voices.reduce(into: [:]) { result, entry in
            guard let engine = EngineKind(rawValue: entry.key) else { return }
            result[entry.key] = stored(entry.value, for: engine)
        }
    }

    /// Keeps settings.json small.
    static let limit = 50

    enum AddError: Error, Equatable {
        case empty, hasSpaces, builtIn, duplicate, full, notSupported

        var message: String {
            switch self {
            case .empty: return "Enter a voice ID."
            case .hasSpaces: return "Voice IDs have no spaces."
            case .builtIn: return "That voice is built in; it's always in the list."
            case .duplicate: return "That voice is already saved."
            case .full: return "You can save up to \(SavedVoices.limit) voices per provider."
            case .notSupported: return "The macOS built-in voice has its own menu of installed voices."
            }
        }
    }

    /// Only cloud engines, without built-in voices or repeats (e.g. "tide", saved before it became
    /// built in); empty lists dropped.
    static func cleaned(_ all: [String: [String]]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for engine in Credentials.cloudEngines {
            var seen = Set(engine.builtInVoices)
            let list = (all[engine.rawValue] ?? []).filter { seen.insert($0).inserted }
            if !list.isEmpty { result[engine.rawValue] = list }
        }
        return result
    }

    /// The list with `raw` added at the end, or why it can't be.
    static func adding(_ raw: String, for engine: EngineKind, to list: [String]) -> Result<[String], AddError> {
        guard engine != .say else { return .failure(.notSupported) }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return .failure(.empty) }
        guard id.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return .failure(.hasSpaces) }
        guard !engine.builtInVoices.contains(id) else { return .failure(.builtIn) }
        guard !list.contains(id) else { return .failure(.duplicate) }
        guard list.count < limit else { return .failure(.full) }
        return .success(list + [id])
    }
}

final class SettingsStore {
    let url: URL
    private(set) var settings: Settings
    /// Set when an unreadable file was set aside at load.
    private(set) var recoveredFromBadFile = false

    init(url: URL) {
        self.url = url
        settings = Settings()
        guard let data = try? Data(contentsOf: url) else { return }
        if let loaded = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = loaded
        } else {
            // Keep the broken file for the user; start from defaults.
            let bad = url.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: bad)
            try? FileManager.default.moveItem(at: url, to: bad)
            recoveredFromBadFile = true
        }
    }

    func update(_ change: (inout Settings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        settings = next
        save()
    }

    /// Atomic write: a private temp file in the same folder, then rename.
    func save() {
        SonicBoomHome.ensurePrivateFolder(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".settings.json.tmp")
        FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600])
        if rename(temp.path, url.path) != 0 { try? FileManager.default.removeItem(at: temp) }
    }
}

/// Moves 0.2.0's settings and log into ~/.sonic-boom and removes Sonic Boom's own leftovers in
/// ~/Library. Safe to run on every launch: each step does nothing once done. Only these exact
/// Sonic Boom paths are touched.
struct LegacyMigration {
    /// The bundle ID before 0.5.0. Its leftovers are cleaned here; the app now uses
    /// io.github.frank1ebaby.sonic-boom (Info.plist), frozen for good.
    static let oldBundleID = "local.sonic-boom.app"

    let home: SonicBoomHome
    /// The user's ~/Library (a temporary folder in tests).
    let library: URL
    /// The old preferences domain (UserDefaults.standard in the app, a test suite in tests).
    let oldDefaults: UserDefaults
    let oldDomain: String

    struct Report: Equatable {
        var settingsMoved = false
        var logMoved = false
        var removed: [String] = []
    }

    var leftovers: [URL] {
        [library.appendingPathComponent("Logs/Sonic Boom"),
         library.appendingPathComponent("Application Support/Sonic Boom"),
         library.appendingPathComponent("Caches/\(Self.oldBundleID)"),
         library.appendingPathComponent("HTTPStorages/\(Self.oldBundleID)"),
         library.appendingPathComponent("Saved Application State/\(Self.oldBundleID).savedState")]
    }

    var oldPreferencesFile: URL { library.appendingPathComponent("Preferences/\(oldDomain).plist") }

    func run() -> Report {
        var report = Report()
        let fm = FileManager.default
        SonicBoomHome.ensurePrivateFolder(home.root)

        // 1. Settings, only if the new file doesn't exist yet.
        let old = oldDefaults.persistentDomain(forName: oldDomain) ?? [:]
        if !fm.fileExists(atPath: home.settingsURL.path), old["engine"] != nil || old["muted"] != nil
            || old.keys.contains(where: { $0.hasPrefix("tone.") }) {
            var settings = Settings()
            if let engine = old["engine"] as? String, EngineKind(rawValue: engine) != nil { settings.engine = engine }
            for (key, value) in old where key.hasPrefix("tone.") {
                if let voice = value as? String, !voice.isEmpty { settings.voices[String(key.dropFirst(5))] = voice }
            }
            settings.muted = old["muted"] as? Bool ?? false
            let store = SettingsStore(url: home.settingsURL)
            store.update { $0 = settings }
            store.save()
            report.settingsMoved = true
        }
        if !old.isEmpty {
            oldDefaults.removePersistentDomain(forName: oldDomain)
            // Let the preferences service write its (now empty) file before we delete it below;
            // otherwise that write can land afterwards and bring the file back.
            oldDefaults.synchronize()
        }
        if fm.fileExists(atPath: oldPreferencesFile.path) {
            try? fm.removeItem(at: oldPreferencesFile)
            report.removed.append(oldPreferencesFile.path)
        }

        // 2. Log, only if there's no new log yet.
        let oldLog = library.appendingPathComponent("Logs/Sonic Boom/speech.log")
        if fm.fileExists(atPath: oldLog.path), !fm.fileExists(atPath: home.speechLogURL.path) {
            SonicBoomHome.ensurePrivateFolder(home.logsURL)
            if (try? fm.moveItem(at: oldLog, to: home.speechLogURL)) != nil {
                chmod(home.speechLogURL.path, 0o600)
                report.logMoved = true
            }
        }

        // 3. Leftover folders.
        for url in leftovers where fm.fileExists(atPath: url.path) {
            if (try? fm.removeItem(at: url)) != nil { report.removed.append(url.path) }
        }
        return report
    }
}

/// Window frames are saved as `NSWindow.frameDescriptor` strings ("x y w h screen…").
enum SavedFrame {
    /// The window rect in a saved frame string, or nil if it isn't one.
    static func rect(from frame: String) -> NSRect? {
        let numbers = frame.split(separator: " ").prefix(4).compactMap { Double($0) }
        guard numbers.count == 4, numbers[2] > 0, numbers[3] > 0 else { return nil }
        return NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}
