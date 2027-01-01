// Sonic Boom — a tiny window that speaks whatever is typed into it.
//
// Built for computer-use agents: they can open this app, click the text box, type, and press
// Return to be heard. The `boom` CLI sends text to the same app over a private socket. Speech is
// synthesized and played inside the app (see app/Speech); nothing else needs to be installed.
//
// Build: scripts/build.sh (swiftc, no Xcode project).

import AppKit
import Combine
import SwiftUI

// MARK: - Entry

@main
enum Entry {
    static func main() {
        // Socket writes to a client that already hung up must fail with EPIPE, not kill the app.
        signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst())
        let name = (CommandLine.arguments.first as NSString?)?.lastPathComponent ?? ""
        if name == "boom" || args.first == "--cli" {
            exit(BoomCLI.run(args))
        }
        SonicBoomApp.main()
    }
}

struct SpokenLine: Identifiable {
    let id: UUID
    let date = Date()
    let text: String
    let engine: EngineKind
    let voice: String
    let fromCLI: Bool
    /// Which agent sent it, when known (0.10.0).
    let from: String?
    var status: LineStatus
    /// The length limit it was over, if it was: only the short notice was read (0.8.0).
    var tooLongFor: Int?
    /// The caller's session ID, if it gave one (0.12.0). For programs only, never shown.
    var session: String?

    /// Who is speaking, for the menu and `boom --status`.
    var speakerName: String { from ?? (fromCLI ? "boom" : "Sonic Boom window") }
}

// MARK: - Model

@MainActor
final class BoomModel: ObservableObject {
    static let shared = BoomModel()
    /// Messages shown in the window. Memory only: cleared when the app quits.
    static let historyLimit = 10

    @Published var engine: EngineKind {
        didSet {
            store.update { $0.engine = engine.rawValue }
            voice = savedVoice(for: engine)
        }
    }
    /// Voice id in the window's field; remembered separately for each engine. The field starts with
    /// the engine's default; a cloud engine refuses to speak while it's blank (0.4.0).
    @Published var voice: String {
        didSet { store.update { [engine, voice] in $0.voices[engine.rawValue] = SavedVoices.stored(voice, for: engine) } }
    }
    /// Compact and Pin: just the text box, Speak and Expand, pinned above other apps on every
    /// desktop, so an agent working in a browser can still reach it without it taking much room.
    @Published var compact: Bool {
        didSet {
            guard oldValue != compact else { return }
            store.update { [compact] in $0.compact = compact }
            // While the layouts swap, the window passes through sizes nobody chose (the full
            // layout's minimum, for one); none of them is saved as a layout's size (0.8.0, Mac mini
            // run: compact reopened at the full window's minimum).
            switchingLayout += 1
            // After SwiftUI has swapped the layout, so the window's minimum size already fits it.
            DispatchQueue.main.async { [weak self] in
                self?.applyCompact(resize: true)
                self?.requestFocus()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.switchingLayout -= 1 }
            }
        }
    }
    /// The "?" popover that explains Compact and Pin.
    @Published var showCompactHelp = false
    /// The "?" beside the Voice ID field.
    @Published var showVoiceHelp = false
    @Published var muted: Bool {
        didSet {
            guard controller.muted != muted else { return }
            controller.setMuted(muted)
            store.update { [muted] in $0.muted = muted }
            setStatus(muted ? "Muted." : "Engine Ready.")
        }
    }
    /// Text box contents. Kept here rather than in view @State: the Command Line Tools
    /// toolchain lacks the SwiftUI macro plugin that @State needs.
    @Published var draft = "" { didSet { draftLength = TextCleaner.clean(draft).count } }
    /// How long the draft is once cleaned up, which is what the limit counts (0.12.1).
    private(set) var draftLength = 0
    @Published private(set) var lines: [SpokenLine] = []
    @Published private(set) var status = "Loading your shell settings…"
    @Published private(set) var statusIsError = false
    /// Orange: it worked, but not as asked (spoken with the macOS voice instead) (0.8.0).
    @Published private(set) var statusIsWarning = false
    /// Voices installed for macOS say, grouped for the window's menu (loaded at launch).
    @Published private(set) var sayVoiceSections: [SayVoiceSection] = []
    /// Where each cloud engine's key comes from (Settings, ~/.zshrc, or nowhere).
    @Published private(set) var keySources: [EngineKind: KeySource] = [:]
    /// The latest Save, Remove or Test result per engine, shown on the Settings page.
    @Published private(set) var keyMessages: [EngineKind: KeyMessage] = [:]
    // MARK: Settings ▸ General (0.12.1)

    @Published var maxCharacters: Int {
        didSet {
            controller.maxCharacters = maxCharacters
            store.update { [maxCharacters] in $0.maxCharacters = maxCharacters }
        }
    }
    /// What's typed in the Longest message field while it's being edited; a valid number counts at once.
    @Published var typedLength: String? {
        didSet {
            if let value = typedLength.flatMap(SpeakingLimits.length(typed:)), value != maxCharacters { maxCharacters = value }
        }
    }
    /// "Saved" beside the field, for a moment after a number was entered.
    @Published private(set) var lengthSaved = false
    private var lengthBefore: Int?
    private var savedNotice = 0

    private var returnPressed = false

    /// Return: leaves the field, so it's clear the number counts. A wrong one stays, with the warning.
    func submitLength() {
        returnPressed = true
        // A moment later: macOS ends the editing and then selects the number again.
        DispatchQueue.main.async { [self] in
            returnPressed = false
            if let typedLength, SpeakingLimits.length(typed: typedLength) == nil { return }
            lengthBefore = nil
            typedLength = nil
            settingsWindow?.makeFirstResponder(nil)
            showLengthSaved()
        }
    }

    func editingLength(_ began: Bool) {
        if began {
            lengthBefore = maxCharacters
            return
        }
        // A moment later: the field hands over its text once more as it ends.
        DispatchQueue.main.async { [self] in
            guard !returnPressed else { return }
            typedLength = nil
            if let lengthBefore, lengthBefore != maxCharacters { showLengthSaved() }
            lengthBefore = nil
        }
    }

    private func showLengthSaved() {
        lengthSaved = true
        savedNotice += 1
        let notice = savedNotice
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [self] in
            if notice == savedNotice { lengthSaved = false }
        }
    }

    var speakingIsDefault: Bool {
        maxCharacters == SpeakingLimits.standardLength && maxTogether == SpeakingLimits.mostTogether && cloudFallback
    }
    func restoreSpeakingDefaults() {
        typedLength = nil
        maxCharacters = SpeakingLimits.standardLength
        maxTogether = SpeakingLimits.mostTogether
        cloudFallback = true
    }
    @Published var maxTogether: Int {
        didSet {
            controller.maxTogether = maxTogether
            store.update { [maxTogether] in $0.maxTogether = maxTogether }
        }
    }
    @Published var cloudFallback: Bool {
        didSet {
            controller.cloudFallback = cloudFallback
            store.update { [cloudFallback] in $0.cloudFallback = cloudFallback }
        }
    }
    /// Open at login: what macOS says, and why changing it didn't work (LoginItem.swift).
    var loginItem = LoginItem()
    @Published var loginItemState = LoginItem.State.off
    @Published var loginItemMessage: String?

    // MARK: Updates (0.5.1); the logic is in UpdateChecks.swift.

    /// This copy's version (Info.plist).
    let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    /// Settings ▸ About: check GitHub for a newer release once a day.
    @Published var checkForUpdates: Bool {
        didSet { store.update { [checkForUpdates] in $0.checkForUpdates = checkForUpdates } }
    }
    /// What the daily check found and what the person was shown (~/.sonic-boom/update.json).
    @Published var updateCache = Updates.Cache()
    /// The latest manual check's result, shown in Settings ▸ About.
    @Published var updateCheckMessage: String?
    @Published var isCheckingForUpdates = false
    /// How this copy was installed (0.7.0): a release copy updates itself, a self-built one from source.
    let copyKind = Distribution.kind(of: Bundle.main.bundleURL)
    /// The `boom` command link, as last looked at (Settings ▸ General).
    @Published var boomLinkStatus: BoomLink.Status = .missing
    /// Whether a new Terminal window would find it; nil until asked, or if zsh can't be read.
    @Published var boomOnPath: Bool?
    /// The last install/remove result, shown under the status.
    @Published var boomLinkMessage: String?
    /// "Update Now" (release copies): running, and what it is doing or why it stopped.
    @Published var isUpdating = false
    /// Settings ▸ About's release notes (0.8.0): loaded when the page opens or on Refresh.
    @Published var releaseNotes: [ReleaseNotes.Release] = []
    @Published var releaseNotesLoading = false
    @Published var releaseNotesError: String?
    /// The open Settings page, so "What's New" can open Settings ▸ About. Settings opens on General:
    /// closing it goes back there (0.12.1).
    @Published var settingsTab: SettingsTab = .general
    @Published var updateProgress: String?

    /// Bumped to ask the text box to take keyboard focus.
    @Published private(set) var focusRequest = 0
    /// Bumped when the text stays because it wasn't spoken: it's selected, so typing replaces it.
    @Published private(set) var selectRequest = 0

    /// Messages playing now, oldest first; several agents can speak at once (0.10.0). Kept apart from
    /// `lines`, which can be cleared or outgrown while a message still plays.
    @Published private(set) var speaking: [SpokenLine] = []
    var isSpeaking: Bool { !speaking.isEmpty }

    /// How many sessions the user muted with `boom --mute --session` (0.12.0); kept up to date by a watcher.
    @Published private(set) var mutedSessionCount = 0
    private let mutedSessions: MutedSessions
    private var mutedSessionsWatcher: MutedSessionsWatcher?

    private func countMutedSessions() {
        let count = mutedSessions.all.count
        if count != mutedSessionCount { mutedSessionCount = count }
    }

    func unmuteAllSessions() {
        do { try mutedSessions.unmuteAll() } catch { setStatus("Couldn't unmute every session: \(error).", error: true) }
        countMutedSessions()
    }

    func requestFocus() { focusRequest += 1 }

    func clearHistory() { lines.removeAll() }

    let home = SonicBoomHome()
    let store: SettingsStore
    let controller: SpeechController
    let secrets: SecretStore
    /// Keys saved in the Keychain, and Sonic Boom's own variables from ~/.zshrc (nothing else from
    /// the shell is kept); in memory only.
    private var savedKeys: [String: String] = [:]
    private(set) var shellEnvironment: [String: String] = [:]
    /// Tests started from Settings.
    private var keyTests = KeyTests()
    private var server: BoomServer?
    private var ready = false
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []

    private init() {
        // Move 0.2.0's files out of ~/Library (does nothing once done).
        _ = LegacyMigration(home: home, library: FileManager.default.homeDirectoryForCurrentUser
                                .appendingPathComponent("Library"),
                            oldDefaults: .standard, oldDomain: LegacyMigration.oldBundleID).run()
        store = SettingsStore(url: home.settingsURL)
        mutedSessions = MutedSessions(home: home)
        secrets = KeychainStore(home: home)
        // Engines removed in later versions (e.g. 0.2.1's "local") fall back to the defaults.
        store.update { settings in
            settings.voices = SavedVoices.cleanedInUse(settings.voices)
            settings.savedVoices = SavedVoices.cleaned(settings.savedVoices)
            settings.voiceNames = VoiceNames.cleaned(settings.voiceNames, saved: settings.savedVoices)
            let saved = settings.savedVoices[EngineKind.elevenlabs.rawValue] ?? []
            settings.checkedVoices = settings.checkedVoices.filter(saved.contains)
            if ElevenLabsModel(rawValue: settings.elevenLabsModel) == nil {
                settings.elevenLabsModel = ElevenLabsModel.standard.rawValue
            }
            if EngineKind(rawValue: settings.engine) == nil { settings.engine = EngineKind.say.rawValue }
        }
        let saved = store.settings
        let initial = EngineKind(rawValue: saved.engine) ?? .say
        controller = SpeechController(log: SpeechLog(url: home.speechLogURL), muted: saved.muted)
        engine = initial
        voice = saved.voices[initial.rawValue] ?? initial.defaultVoice
        savedVoices = saved.savedVoices
        voiceNames = saved.voiceNames
        checkedVoices = saved.checkedVoices
        elevenLabsModel = ElevenLabsModel(rawValue: saved.elevenLabsModel) ?? .standard
        muted = saved.muted
        compact = saved.compact
        checkForUpdates = saved.checkForUpdates
        maxCharacters = saved.maxCharacters
        maxTogether = saved.maxTogether
        cloudFallback = saved.cloudFallback
        controller.maxCharacters = saved.maxCharacters
        controller.maxTogether = saved.maxTogether
        controller.cloudFallback = saved.cloudFallback
        updateCache = Updates.loadCache(Updates.cacheURL(home: home))
        controller.onStatus = { [weak self] id, status in self?.lineChanged(id, status) }
        controller.fallbackVoice = { [weak self] text in self?.fallbackSayVoice(for: text) ?? "" }
        startServer()
        mutedSessionsWatcher = MutedSessionsWatcher(home: home) { [weak self] in self?.countMutedSessions() }
        if store.recoveredFromBadFile {
            setStatus("settings.json couldn't be read; it was kept as settings.json.bad and defaults are in use.",
                      error: true)
        }
        Task { await loadCredentials() }
        Task { await loadSayVoices() }
        Task { await runUpdateChecks() }
        Task { await offerBoomCommandIfNeeded() }
    }

    private func loadSayVoices() async {
        let voices = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: SayRunner.installedVoices()) }
        }
        sayVoiceSections = SayRunner.sections(voices, preferredLanguages: Locale.preferredLanguages)
        // A name saved as "Daniel" while macOS now lists "Daniel (English (UK))" (or the other way
        // round): use the listed name, so the menu shows it as chosen, not "not installed" (0.8.0).
        if engine == .say, !voice.isEmpty, let listed = installedSayVoice(matching: voice), listed != voice {
            voice = listed
        }
    }

    /// The macOS voice a failed cloud message falls back to (see `SayRunner.fallbackVoice`).
    func fallbackSayVoice(for text: String) -> String {
        let chosen = store.settings.voices[EngineKind.say.rawValue] ?? ""
        return SayRunner.fallbackVoice(for: text, chosen: installedSayVoice(matching: chosen) ?? chosen,
                                       installed: sayVoiceSections.flatMap(\.voices))
    }

    /// The installed voice with this name, or with the same name apart from the language suffix.
    func installedSayVoice(matching name: String) -> String? {
        let all = sayVoiceSections.flatMap(\.voices).map(\.name)
        if all.contains(name) { return name }
        let base = SayRunner.baseName(name)
        let matches = all.filter { SayRunner.baseName($0) == base }
        return matches.count == 1 ? matches[0] : nil
    }

    /// True if `name` is one of the installed say voices.
    func isInstalledSayVoice(_ name: String) -> Bool { installedSayVoice(matching: name) != nil }

    // MARK: Saved voices (Settings ▸ Voices)

    /// Voice IDs saved per cloud engine, keyed by engine raw value.
    @Published private(set) var savedVoices: [String: [String]]

    func savedVoices(for engine: EngineKind) -> [String] { savedVoices[engine.rawValue] ?? [] }

    /// What the window's Voice ID list offers: the built-in voices, then the saved ones.
    func voiceChoices(for engine: EngineKind) -> [String] { engine.builtInVoices + savedVoices(for: engine) }

    func removeSavedVoice(_ id: String, for engine: EngineKind) {
        setSavedVoices(savedVoices(for: engine).filter { $0 != id }, for: engine)
        setVoiceName(nil, for: id, engine: engine)
        if engine == .elevenlabs {
            setChecked(checkedVoices.filter { $0 != id })
            missingVoices.remove(id)
        }
    }

    // MARK: Voice names (0.9.0)

    /// Names of saved voices, per engine raw value, by ID.
    @Published private(set) var voiceNames: [String: [String: String]]

    /// Every named voice of `engine`: built-in names, then saved ones.
    func namedVoices(for engine: EngineKind) -> [String: String] {
        engine.builtInNames.merging(voiceNames[engine.rawValue] ?? [:]) { builtIn, _ in builtIn }
    }

    /// The name shown for a voice, if it has one.
    func voiceName(_ id: String, for engine: EngineKind) -> String? { namedVoices(for: engine)[id] }

    /// The name, or the ID when it has none.
    func displayVoice(_ id: String, for engine: EngineKind) -> String { voiceName(id, for: engine) ?? id }

    /// "Bella (hpp4…)", for places that show both.
    func voiceWithID(_ id: String, for engine: EngineKind) -> String {
        voiceName(id, for: engine).map { "\($0) (\(id))" } ?? id
    }

    /// The ID a typed voice stands for (an ID, or a voice's name).
    func resolveVoice(_ typed: String, for engine: EngineKind) -> String {
        VoiceNames.resolve(typed, named: namedVoices(for: engine))
    }

    /// Names a saved voice; nil or blank removes the name. Returns why it can't, or nil.
    @discardableResult
    func renameVoice(_ id: String, to name: String?, for engine: EngineKind) -> String? {
        guard savedVoices(for: engine).contains(id) else { return nil }
        let cleaned = name.flatMap(VoiceNames.cleaned)
        if let cleaned, namedVoices(for: engine).contains(where: {
            $0.key != id && $0.value.compare(cleaned, options: .caseInsensitive) == .orderedSame
        }) {
            return "Another \(engine.provider) voice is already called \(cleaned)."
        }
        setVoiceName(cleaned, for: id, engine: engine)
        return nil
    }

    private func setVoiceName(_ name: String?, for id: String, engine: EngineKind) {
        var names = voiceNames[engine.rawValue] ?? [:]
        names[id] = name
        voiceNames[engine.rawValue] = names.isEmpty ? nil : names
        store.update { [names] in $0.voiceNames[engine.rawValue] = names.isEmpty ? nil : names }
    }

    /// A name for a looked-up voice that doesn't clash with another voice's ("Sarah 2").
    private func uniqueName(_ name: String, for id: String, engine: EngineKind) -> String {
        let taken = Set(namedVoices(for: engine).filter { $0.key != id }.values.map { $0.lowercased() })
        var candidate = name
        var n = 2
        while taken.contains(candidate.lowercased()) { candidate = "\(name) \(n)"; n += 1 }
        return candidate
    }

    /// Adds a voice with an optional name. For ElevenLabs the name is looked up (which also
    /// checks the ID); with no key yet, the voice is saved unnamed. Returns a refusal or a note.
    func addVoice(_ typed: String, name: String?, for engine: EngineKind) async -> (added: Bool, message: String?) {
        let id = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        // Checked first, so nothing is looked up for an ID that can't be added anyway.
        if case .failure(let error) = SavedVoices.adding(id, for: engine, to: savedVoices(for: engine)) {
            return (false, error.message)
        }
        if let name = name.flatMap(VoiceNames.cleaned),
           namedVoices(for: engine).values.contains(where: { $0.compare(name, options: .caseInsensitive) == .orderedSame }) {
            return (false, "Another \(engine.provider) voice is already called \(name).")
        }
        var lookedUp: String?
        var found = false
        var note: String?
        if engine == .elevenlabs, name.flatMap(VoiceNames.cleaned) == nil {
            if let key = Credentials.value(Credentials.elevenLabsAPIKey, in: controller.environment) {
                switch await ElevenLabsVoices.lookup(id, apiKey: key) {
                case .success(let name): (lookedUp, found) = (name, true)
                case .failure(.notFound): return (false, ElevenLabsVoices.LookupError.notFound.message)
                // Saved, but unchecked: say so, so the user decides whether to keep it (0.9.1, R2-04).
                case .failure(let error): note = "Saved without checking it with ElevenLabs. \(error.message) If it doesn't speak, remove it."
                }
            } else {
                note = "Saved without checking it with ElevenLabs. Add your ElevenLabs key, and it's checked and named."
            }
        }
        // The list may have changed while looking up.
        guard case .success(let list) = SavedVoices.adding(id, for: engine, to: savedVoices(for: engine)) else {
            return (false, SavedVoices.AddError.duplicate.message)
        }
        setSavedVoices(list, for: engine)
        if let given = name.flatMap(VoiceNames.cleaned) {
            setVoiceName(given, for: id, engine: engine)
        } else if let lookedUp {
            setVoiceName(uniqueName(lookedUp, for: id, engine: engine), for: id, engine: engine)
        }
        if found { markChecked(id) }
        return (true, note)
    }

    // MARK: Checked ElevenLabs voices (0.10.1, R3-02)

    /// Saved ElevenLabs voices known to work (`Settings.checkedVoices`).
    @Published private(set) var checkedVoices: [String]
    /// The ones ElevenLabs says it doesn't have; asked again each time, so not saved.
    @Published private var missingVoices: Set<String> = []

    /// What to say beside a saved voice that isn't known to work. Naming one proves nothing.
    func checkNote(_ id: String, for engine: EngineKind) -> (label: String, help: String, missing: Bool)? {
        guard engine == .elevenlabs, !checkedVoices.contains(id) else { return nil }
        if missingVoices.contains(id) {
            return ("Not found", "\(ElevenLabsVoices.LookupError.notFound.message) Check the ID, or remove it.", true)
        }
        return ("Not checked", "ElevenLabs hasn't confirmed this voice yet. This goes away once it does, or once the voice has spoken.", false)
    }

    private func markChecked(_ id: String) {
        guard savedVoices(for: .elevenlabs).contains(id) else { return }
        missingVoices.remove(id)
        if !checkedVoices.contains(id) { setChecked(checkedVoices + [id]) }
    }

    private func setChecked(_ list: [String]) {
        checkedVoices = list
        store.update { $0.checkedVoices = list }
    }

    /// Asks ElevenLabs about saved voices not known to work yet (added before a key was set, say),
    /// and names those without a name.
    func checkElevenLabsVoices() async {
        guard let key = Credentials.value(Credentials.elevenLabsAPIKey, in: controller.environment) else { return }
        for id in savedVoices(for: .elevenlabs) where !checkedVoices.contains(id) {
            let result = await ElevenLabsVoices.lookup(id, apiKey: key)
            // The key changed or the voice was removed while asking.
            guard key == Credentials.value(Credentials.elevenLabsAPIKey, in: controller.environment) else { return }
            guard savedVoices(for: .elevenlabs).contains(id) else { continue }
            switch result {
            case .success(let name):
                markChecked(id)
                if let name, voiceName(id, for: .elevenlabs) == nil {
                    setVoiceName(uniqueName(name, for: id, engine: .elevenlabs), for: id, engine: .elevenlabs)
                }
            case .failure(.notFound): missingVoices.insert(id)
            case .failure(.badKey), .failure(.noVoicesPermission): return   // the same for every voice
            case .failure(.failed): continue
            }
        }
    }

    // MARK: ElevenLabs model (0.9.0)

    @Published var elevenLabsModel: ElevenLabsModel {
        didSet {
            store.update { [elevenLabsModel] in $0.elevenLabsModel = elevenLabsModel.rawValue }
            refreshKeys()
            // A test result belongs to the model it ran with (0.9.1, R2-05), also one still on its
            // way (0.10.1, R3-03).
            if oldValue != elevenLabsModel {
                keyMessages[.elevenlabs] = nil
                keyTests.forget(.elevenlabs)
            }
        }
    }

    private func setSavedVoices(_ list: [String], for engine: EngineKind) {
        savedVoices[engine.rawValue] = list.isEmpty ? nil : list
        store.update { [list] in $0.savedVoices[engine.rawValue] = list.isEmpty ? nil : list }
    }

    /// The engine's remembered voice, or its default when none was chosen.
    private func savedVoice(for engine: EngineKind) -> String {
        store.settings.voices[engine.rawValue] ?? engine.defaultVoice
    }

    /// Window position lives in settings.json instead of macOS preferences.
    func attach(_ window: NSWindow) {
        window.setFrameAutosaveName("")
        window.isRestorable = false
        if !compact, let frame = store.settings.windowFrame {
            window.setFrame(from: frame)
            // A frame saved by an older, smaller layout must not squeeze this one.
            var f = window.frame
            if f.width < 520 || f.height < 460 {
                f.origin.y -= max(0, 460 - f.height)
                f.size = NSSize(width: max(f.width, 520), height: max(f.height, 460))
                window.setFrame(f, display: false)
            }
        }
        // Each layout remembers its own frame.
        frameSaver = FrameSaver(window: window) { [weak self] frame in
            guard let self, self.switchingLayout == 0 else { return }
            if self.compact { self.store.update { $0.compactFrame = frame } }
            else { self.store.update { $0.windowFrame = frame } }
        }
        mainWindow = window
        applyCompact(resize: compact)
        if stayingHidden { hideAtLogin(window) }
    }

    /// Opened at login, Sonic Boom only goes to the menu bar (0.12.1). Compact and Pin does show its
    /// window: it's there to be reached by agents.
    func startedAtLogin() {
        // macOS 27 opens no window then, by itself. Should another version open one, it's hidden.
        stayingHidden = !compact
        if stayingHidden, let mainWindow { hideAtLogin(mainWindow) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            stayingHidden = false
            if compact, !isWindowShown { showWindow(activate: false) }
        }
    }

    private var stayingHidden = false

    private func hideAtLogin(_ window: NSWindow) {
        window.alphaValue = 0   // never seen, however long SwiftUI takes to show it
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            if stayingHidden { window.close() }   // unless it was asked for meanwhile
            window.alphaValue = 1
        }
    }

    /// The Settings window floats with the compact one, so it never opens hidden behind it.
    func attachSettings(_ window: NSWindow) {
        settingsWindow = window
        applyCompact(resize: false)
        // The pages have their own headings and the sidebar reaches the top, so the title bar is
        // see-through and the title hidden. It still names the window for VoiceOver and agents.
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // Empty, but with one macOS moves the close button in from the corner, onto the sidebar.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        settingsCloseWatch = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in
                self?.settingsTab = .general
                self?.typedLength = nil
            }
        // SwiftUI shows the title again on every page change. Hidden at once, not a moment later:
        // otherwise it flashes.
        settingsTitleWatch = window.observe(\.titleVisibility) { window, _ in
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        }
    }

    private var settingsTitleWatch: NSKeyValueObservation?
    private var settingsCloseWatch: AnyCancellable?

    private weak var mainWindow: NSWindow?
    private weak var settingsWindow: NSWindow?
    /// Makes the main window again after it was closed (0.11.0), or for the first time after a start at
    /// login; SwiftUI's own action, handed over by the app.
    var reopenWindow: (() -> Void)?

    /// Whether the main window is on screen (not closed or minimized).
    var isWindowShown: Bool { mainWindow?.isVisible == true && mainWindow?.isMiniaturized == false }

    /// Shows the main window, wherever it went: closed, minimized or behind other apps (0.11.0).
    func showWindow(activate: Bool = true) {
        stayingHidden = false
        if activate { NSApp.activate(ignoringOtherApps: true) }
        if let mainWindow, mainWindow.isVisible || mainWindow.isMiniaturized {
            mainWindow.deminiaturize(nil)
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            reopenWindow?()
        }
        requestFocus()
    }

    /// Opens Settings on `tab` (or brings it forward).
    func openSettings(_ tab: SettingsTab) {
        settingsTab = tab
        NSApp.activate(ignoringOtherApps: true)
        if let settingsWindow, settingsWindow.isVisible {
            settingsWindow.makeKeyAndOrderFront(nil)
            return
        }
        // Newer macOS ignores showSettingsWindow: from code, so press the app menu's own
        // "Settings…" item (⌘,), which always opens the Settings scene.
        if let appMenu = NSApp.mainMenu?.items.first?.submenu,
           let index = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }) {
            appMenu.performActionForItem(at: index)
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    static let compactSize = NSSize(width: 380, height: 160)

    /// Floats (or not) and, when `resize`, moves the window to the saved frame of its layout. A
    /// first compact window keeps the full window's top-left corner.
    private func applyCompact(resize: Bool) {
        for window in [mainWindow, settingsWindow].compactMap({ $0 }) {
            window.level = compact ? .floating : .normal
        }
        // Only the main window follows the user to every Space and over full-screen apps.
        guard let window = mainWindow else { return }
        let everywhere: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if compact { window.collectionBehavior.formUnion(everywhere) }
        else { window.collectionBehavior.subtract(everywhere) }
        guard resize else { return }

        let current = window.frame
        let saved = compact ? store.settings.compactFrame : store.settings.windowFrame
        let size = compact ? Self.compactSize : NSSize(width: 600, height: 580)
        // The saved rect itself, not the window's frame after setting it: the old layout's minimum
        // size may already have pushed that out (0.9.1, R2-02: compact reopened at 544 × 492).
        let fresh = NSRect(x: current.minX, y: current.maxY - size.height, width: size.width, height: size.height)
        var target = saved.flatMap(SavedFrame.rect(from:)) ?? fresh
        // A frame saved on a screen that's gone isn't restored off-screen.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(target) }) { target = fresh }
        window.setFrame(target, display: true)
        // Set it again once SwiftUI has swapped the layout and its minimum size.
        for delay in [0.0, 0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak window] in
                guard let window, window.frame != target else { return }
                window.setFrame(target, display: true)
            }
        }
    }
    private var frameSaver: FrameSaver?
    /// Above zero while Compact and Pin or Expand is moving the window (see `compact`).
    private var switchingLayout = 0

    private func startServer() {
        let server = BoomServer(path: home.socketPath) { request in await BoomModel.shared.handle(request) }
        do {
            try server.start()
            self.server = server
        } catch {
            setStatus("The boom command can't reach this window: \(error).", error: true)
        }
    }

    func shutdown() {
        controller.stop()
        server?.stop()
    }

    /// Reads the keys once at launch, off the main thread: those saved in the Keychain, and the
    /// ~/.zshrc environment (GUI apps don't inherit it, so an interactive zsh prints it; see
    /// ShellEnvironment). Both stay in memory only.
    private func loadCredentials() async {
        let secrets = self.secrets
        async let shell = Self.offMain { ShellEnvironment.capture(keeping: Credentials.shellVariables) }
        async let saved = Self.offMain { () -> ([String: String], String?) in
            do { return (try secrets.load(), nil) } catch { return ([:], "\(error)") }
        }
        let (loaded, (keys, keychainError)) = await (shell, saved)
        shellEnvironment = loaded
            ?? ShellEnvironment.keeping(Credentials.shellVariables, from: ProcessInfo.processInfo.environment)
        savedKeys = keys
        refreshKeys()
        if let keychainError {
            setStatus("Couldn't read the keys saved in Settings (\(keychainError)).", error: true)
        } else if loaded == nil {
            setStatus("Couldn't read ~/.zshrc settings; only keys saved in Settings are used.", error: true)
        } else if !statusIsError {
            setStatus(muted ? "Muted." : "Engine Ready.")
        }
        ready = true
        readyWaiters.forEach { $0.resume() }
        readyWaiters.removeAll()
    }

    nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: work()) }
        }
    }

    private func refreshKeys() {
        var environment = Credentials.merge(saved: savedKeys, shell: shellEnvironment)
        environment[EngineFactory.elevenLabsModelKey] = elevenLabsModel.rawValue
        controller.environment = environment
        var sources: [EngineKind: KeySource] = [:]
        for engine in Credentials.cloudEngines {
            sources[engine] = Credentials.source(engine, saved: savedKeys, shell: shellEnvironment)
        }
        keySources = sources
    }

    func keySource(_ engine: EngineKind) -> KeySource {
        engine == .say ? .saved : keySources[engine] ?? .none
    }

    /// A saved value, for the Settings page (keys are shown masked there).
    func savedValue(_ name: String) -> String? { Credentials.value(name, in: savedKeys) }

    /// The value in use from ~/.zshrc, for showing the Resource ID it supplies.
    func shellValue(_ name: String) -> String? { Credentials.value(name, in: shellEnvironment) }

    /// Replaces `engine`'s saved keys with `values` (an empty dictionary removes them). Re-reads
    /// the Keychain first so the other engine's keys are kept even if the launch read failed.
    func saveKeys(_ engine: EngineKind, _ values: [String: String]) async {
        let secrets = self.secrets
        let names = Credentials.names(engine)
        let result = await Self.offMain { () -> ([String: String]?, String?) in
            do {
                var all = try secrets.load()
                for name in names { all[name] = Credentials.value(name, in: values) }
                for name in Credentials.retiredNames(engine) { all[name] = nil }
                try secrets.save(all)
                return (all, nil)
            } catch {
                return (nil, "\(error)")
            }
        }
        if let all = result.0 {
            savedKeys = all
            refreshKeys()
            keyTests.forget(engine)   // it ran with the old key
            // Another key can be another account, with other voices.
            if engine == .elevenlabs {
                setChecked([])
                missingVoices = []
            }
            let removing = values.isEmpty
            keyMessages[engine] = KeyMessage(removing ? "Removed the saved \(engine.provider) key." : "Saved to your Keychain.")
        } else {
            keyMessages[engine] = KeyMessage("Couldn't save: \(result.1 ?? "unknown error").", isError: true)
        }
    }

    func showKeyMessage(_ engine: EngineKind, _ text: String, isError: Bool = false) {
        keyMessages[engine] = KeyMessage(text, isError: isError)
    }

    /// What a test ran with, for its result: ElevenLabs names its model (0.9.1, R2-05).
    private func testedName(_ engine: EngineKind) -> String {
        engine == .elevenlabs ? "\(engine.label) \(elevenLabsModel.label)" : engine.label
    }

    /// Speaks a short line with `engine`. The user judges it by ear; Settings shows only a failure.
    func testKey(_ engine: EngineKind) {
        guard keySource(engine) != .none else {
            keyMessages[engine] = KeyMessage("No key yet: save one first.", isError: true)
            return
        }
        let text = "This is \(engine.label), ready to speak."
        let (result, id) = start(text, engine: engine, voice: savedVoice(for: engine))
        if let id {
            keyTests.start(engine, id: id, name: testedName(engine))
            keyMessages[engine] = nil   // the user hears the result; only a failure is shown
        } else {
            keyMessages[engine] = KeyMessage(result == "muted" ? "Muted: turn off Mute to test."
                                             : result == "busy" ? "Too many are speaking; try again in a moment."
                                             : "Couldn't start the test.", isError: true)
        }
    }

    func waitUntilReady() async {
        if ready { return }
        await withCheckedContinuation { readyWaiters.append($0) }
    }

    /// Requests from the boom CLI.
    func handle(_ request: BoomRequest) async -> BoomReply {
        switch request.cmd {
        case .speak:
            await waitUntilReady()
            // `boom` looked before sending, but the user may have muted it since (0.12.0).
            if let session = request.speaker.flatMap(Caller.session(key:)), mutedSessions.contains(session) {
                return BoomReply(ok: true, result: "session-muted", update: updateForReply(status: false))
            }
            let engine = request.engine.flatMap(EngineKind.init(rawValue:)) ?? self.engine
            // `--tone` takes an ID or a voice's name (0.9.0).
            let voice = request.voice.map { resolveVoice($0, for: engine) }
                ?? (engine == self.engine ? self.voice : savedVoice(for: engine))
            let result = start(request.text ?? "", engine: engine, voice: voice,
                               caller: Caller(key: request.speaker ?? Caller.unknown.key,
                                              name: request.from.flatMap(VoiceNames.cleaned))).result
            return BoomReply(ok: true, result: result, speaking: result == "busy" ? speaking.count : nil,
                             update: updateForReply(status: false))
        case .mute, .unmute:
            muted = request.cmd == .mute
            return BoomReply(ok: true, muted: muted, update: updateForReply(status: false))
        case .stop:
            controller.stop(only: request.speaker)   // everyone, unless one was named
            // A name also stops sessions that go by it: their key is the session ID (0.12.0).
            for line in speaking {
                guard let session = line.session, let name = line.from, request.speaker == Caller.key(name: name) else { continue }
                controller.stop(only: Caller.key(session: session))
            }
            return BoomReply(ok: true, update: updateForReply(status: false))
        case .status:
            await waitUntilReady()   // key sources are known once the launch read is done
            var keys: [String: String] = [:]
            for engine in Credentials.cloudEngines { keys[engine.rawValue] = keySource(engine).rawValue }
            var names: [String: [String: String]] = [:]
            for engine in Credentials.cloudEngines { names[engine.rawValue] = namedVoices(for: engine) }
            return BoomReply(ok: true, muted: muted, engine: engine.rawValue, voice: voice, keys: keys,
                             speaking: speaking.count,
                             speakers: speaking.map { .init(name: $0.speakerName, session: $0.session) }, compact: compact, savedVoices: savedVoices, voiceNames: names,
                             elevenLabsModel: elevenLabsModel.rawValue, update: updateForReply(status: true))
        }
    }

    /// Speaks with the window's engine and voice; returns the result ("accepted", "muted",
    /// "no-voice", "empty", "busy").
    @discardableResult
    func speak(_ raw: String) -> String {
        start(raw, engine: engine, voice: voice).result
    }

    /// Speaks what's in the text box. Text that couldn't be spoken stays, to send again (0.12.1; only
    /// a missing voice ID used to keep it).
    func speakDraft() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch speak(draft) {
        case "no-voice", "muted", "busy": selectRequest += 1
        default: draft = ""
        }
        requestFocus()
    }

    /// Starts a line for the window, or for a `boom` caller; returns the CLI result word and, when
    /// accepted, the line's id.
    private func start(_ raw: String, engine: EngineKind, voice rawVoice: String,
                       caller: Caller? = nil) -> (result: String, id: UUID?) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let voice = rawVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return ("empty", nil) }
        // A cloud engine needs a voice: a blank field is an error, not a hidden default.
        if engine != .say, voice.isEmpty, !controller.muted {
            setStatus("Enter a voice ID.", error: true)
            return ("no-voice", nil)
        }
        switch controller.speak(text, engine: engine, voice: voice, speaker: caller?.key ?? Caller.window) {
        case .muted:
            setStatus("Muted. Unmute to speak.", error: true)
            return ("muted", nil)
        case .empty:
            return ("empty", nil)
        case .busy:
            // The caller is told; the window's status keeps showing what's playing.
            if caller == nil { setStatus("\(SpeakingLimits.full(speaking.count)).", error: true) }
            return ("busy", nil)
        case .accepted(let id):
            let shown = voice.isEmpty ? (engine == .say ? "system voice" : engine.defaultVoice) : voice
            var line = SpokenLine(id: id, text: text, engine: engine, voice: shown, fromCLI: caller != nil,
                                  from: caller?.name, status: .speaking)
            line.session = caller?.session
            if TextCleaner.clean(text).count > maxCharacters { line.tooLongFor = maxCharacters }
            lines.insert(line, at: 0)
            if lines.count > BoomModel.historyLimit { lines.removeLast(lines.count - BoomModel.historyLimit) }
            speaking.append(line)
            showPlaying()
            return ("accepted", id)
        }
    }

    /// The status line for what's playing now, or for nothing.
    private func showPlaying() {
        guard let line = speaking.last else { return setStatus(muted ? "Muted." : "Engine Ready.") }
        if speaking.count > 1 {
            setStatus("\(speaking.count) speaking at once.")
        // Without a key the macOS voice speaks at once: say so rather than "via Doubao".
        } else if line.engine != .say, keySource(line.engine) == .none, cloudFallback {
            setStatus("Speaking via the macOS built-in voice: no \(line.engine.label) key yet.")
        } else {
            setStatus("Speaking via \(line.engine.label).")
        }
    }

    private func lineChanged(_ id: UUID, _ status: LineStatus) {
        if let index = lines.firstIndex(where: { $0.id == id }) { lines[index].status = status }
        guard status != .speaking, let index = speaking.firstIndex(where: { $0.id == id }) else { return }
        let line = speaking.remove(at: index)
        let engine = line.engine
        if status == .spoken, engine == .elevenlabs { markChecked(line.voice) }
        if let (tested, testedName) = keyTests.finish(id) {
            // A reason may end in its own full stop (a 3.0 voice refusal does, 0.8.0).
            func sentence(_ reason: String) -> String { reason.hasSuffix(".") ? String(reason.dropLast()) : reason }
            switch status {
            case .spoken:
                // The result shows here too, for anyone who missed the audio (0.8.0).
                keyMessages[tested] = KeyMessage("Test spoken with \(testedName).")
            case .fellBack(let reason):
                keyMessages[tested] = KeyMessage("Failed: \(sentence(reason)). The macOS built-in voice read it instead.", isError: true)
            case .failed(let reason): keyMessages[tested] = KeyMessage("Failed: \(sentence(reason)).", isError: true)
            case .interrupted: keyMessages[tested] = KeyMessage("The test was interrupted.")
            default: break
            }
        }
        switch status {
        // It was heard, just not with the engine asked for: orange, not red (0.8.0). The reason
        // is in Recent.
        case .fellBack:
            setStatus("Spoken with the macOS built-in voice: \(engine.label) didn't work.", warning: true)
        case .failed: setStatus("\(engine.label) failed.", error: true)
        // Spoken, or cut off by Stop, Mute or a newer message: what's still playing, else idle.
        default: showPlaying()
        }
    }

    private func setStatus(_ text: String, error: Bool = false, warning: Bool = false) {
        status = text
        statusIsError = error
        statusIsWarning = warning && !error
    }
}

// MARK: - Window helpers

/// Reports the window's frame whenever it's moved or resized.
@MainActor
final class FrameSaver: NSObject {
    private let onChange: (String) -> Void

    init(window: NSWindow, onChange: @escaping (String) -> Void) {
        self.onChange = onChange
        super.init()
        for name in [NSWindow.didMoveNotification, NSWindow.didEndLiveResizeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)), name: name, object: window)
        }
    }

    @objc private func changed(_ note: Notification) {
        if let window = note.object as? NSWindow { onChange(window.frameDescriptor) }
    }
}

/// Hands the hosting NSWindow to `onWindow` once, when the view joins it.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { ReaderView(onWindow: onWindow) }
    func updateNSView(_ view: NSView, context: Context) {}

    final class ReaderView: NSView {
        let onWindow: (NSWindow) -> Void
        private var attached = false
        init(onWindow: @escaping (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !attached else { return }
            attached = true
            onWindow(window)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) weak var shared: AppDelegate?
    private var menuBarIcon: MenuBarIcon?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        let atLogin = LoginItem.startedApp(NSAppleEventManager.shared().currentAppleEvent)
        MainActor.assumeIsolated {
            menuBarIcon = MenuBarIcon(model: .shared)
            if atLogin { BoomModel.shared.startedAtLogin() }
        }
    }

    /// Closing the window keeps Sonic Boom in the menu bar, ready for `boom` (0.11.0; it used to quit).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A click on the Dock icon, or opening the app again, brings the window back. macOS has already
    /// activated the app if it should be: `boom` opens it with `open -g`, which must never take focus.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated {
            if BoomModel.shared.isWindowShown { return true }
            BoomModel.shared.showWindow(activate: false)
            return false
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { BoomModel.shared.shutdown() }
    }
}

struct SonicBoomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = BoomModel.shared
    @Environment(\.openWindow) private var openWindow

    init() {
        // macOS mustn't restore which windows were open: after a crash with only Settings open, it
        // started the app without its window, and nothing could bring that back (0.12.0). The window's
        // size and place are in settings.json.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        // Handed over here, not by the window: opened at login, there has never been one (0.12.1).
        let _ = model.reopenWindow = { [openWindow] in openWindow(id: "main") }
        Window("Sonic Boom", id: "main") {
            ContentView().environmentObject(model)
        }
        .defaultSize(width: 600, height: 580)
        // The window's minimum size follows the layout: full or mini.
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await model.checkFromMenu() } }
            }
        }

        // ⌘, and the app menu's "Settings…".
        SwiftUI.Settings {
            SettingsView().environmentObject(model)
        }
    }
}
