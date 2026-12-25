// The Settings page (⌘,): API keys for the cloud engines, saved in the macOS login Keychain.
// Every control has visible text that matches its accessibility name, for people and agents.

import SwiftUI

/// A Save, Remove or Test result for one engine.
struct KeyMessage: Equatable {
    let text: String
    let isError: Bool

    init(_ text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }
}

/// What's typed in the key fields. Kept outside the view: the Command Line Tools toolchain lacks
/// the SwiftUI macro plugin that @State needs. Cleared after a successful save.
@MainActor
final class KeyDrafts: ObservableObject {
    static let shared = KeyDrafts()

    @Published var doubaoAPIKey = ""
    @Published var doubaoResourceID = ""
    @Published var deepSeekAPIKey = ""
    @Published var elevenLabsAPIKey = ""
}

/// The Settings tabs.
enum SettingsTab: Hashable { case providers, voices, general, updates }

/// The Settings window (⌘,): one toolbar tab per group, in the standard macOS style.
struct SettingsView: View {
    @EnvironmentObject private var model: BoomModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            ProvidersSettings()
                .tabItem { Label("TTS API Providers", systemImage: "waveform") }
                .tag(SettingsTab.providers)
            VoicesSettings()
                .tabItem { Label("Voices", systemImage: "person.wave.2") }
                .tag(SettingsTab.voices)
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            UpdatesSettings()
                .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
                .tag(SettingsTab.updates)
        }
        .background(WindowReader { model.attachSettings($0) })
    }
}

/// TTS API Providers: keys for the cloud engines.
struct ProvidersSettings: View {
    @EnvironmentObject private var model: BoomModel
    @ObservedObject private var drafts = KeyDrafts.shared

    var body: some View {
        Form {
            Section {
                keyField("API key", "Doubao API key", Credentials.doubaoAPIKey, $drafts.doubaoAPIKey)
                row("Resource ID") {
                    TextField("Doubao resource ID", text: $drafts.doubaoResourceID, prompt: Text(resourcePrompt))
                        .help("Optional. Leave blank for seed-tts-2.0.")
                }
                actions(.cloud, tests: [("Test", .doubao), ("Test Legacy", .cloud)], save: saveDoubao)
            } header: {
                header("Doubao (Volcengine)", .cloud)
            } footer: {
                Text("Use an API key from the Volcengine console. One key works for both Doubao and Doubao (legacy); the resource ID is used by Doubao (legacy) only.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                keyField("API key", "DeepSeek API key", Credentials.deepSeekAPIKey, $drafts.deepSeekAPIKey)
                actions(.deepseek, tests: [("Test", .deepseek)], save: saveDeepSeek)
            } header: {
                header("DeepSeek", .deepseek)
            }

            Section {
                keyField("API key", "ElevenLabs API key", Credentials.elevenLabsAPIKey, $drafts.elevenLabsAPIKey)
                row("Model") {
                    Picker("ElevenLabs model", selection: $model.elevenLabsModel) {
                        ForEach(ElevenLabsModel.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                actions(.elevenlabs, tests: [("Test", .elevenlabs)], save: saveElevenLabs)
            } header: {
                header("ElevenLabs", .elevenlabs)
            } footer: {
                Text("Use an API key from your ElevenLabs account (Developers ▸ API Keys). If you restrict it, allow Text to Speech: Access and Voices: Read. \(model.elevenLabsModel.label): \(model.elevenLabsModel.note.lowercased()). Free accounts can only use their own voices through the API, not Voice Library voices.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Text("""
                export DOUBAO_API_KEY="…"
                export DOUBAO_RESOURCE_ID="…"
                export DEEPSEEK_API_KEY="…"
                export ELEVENLABS_API_KEY="…"
                """)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                // No .accessibilityLabel here: on selectable text it made SwiftUI resolve the label
                // through itself forever once the tab was shown again, and an accessibility read
                // (a computer-use agent) crashed the app (0.9.1). tests/test_accessibility.sh.
                .textSelection(.enabled)
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Use environment variables")
                    Text("Prefer the terminal? Add the lines you need to ~/.zshrc, then reopen Sonic Boom.")
                        .font(.body).fontWeight(.regular).foregroundStyle(.secondary)
                }
            } footer: {
                Text("DOUBAO_RESOURCE_ID is optional. Keys saved above are used first; they are kept in your macOS login Keychain (item \"Sonic Boom\"), never in files or logs.")
                    .font(.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if drafts.doubaoResourceID.isEmpty {
                drafts.doubaoResourceID = model.savedValue(Credentials.doubaoResourceID) ?? ""
            }
        }
    }

    // MARK: Pieces

    private func header(_ title: String, _ engine: EngineKind) -> some View {
        let source = model.keySource(engine)
        return HStack {
            Text(title)
            Spacer()
            Text("Key: \(source.label)")
                .font(.caption)
                .foregroundStyle(source == .none ? Color.orange : Color.secondary)
                .accessibilityLabel("\(title) key: \(source.label)")
        }
    }

    /// A password field; a saved key shows only as "Saved ••••1a2b" in the empty field.
    /// `spoken` is the accessibility name: it says which engine, since both have an "API key".
    private func keyField(_ label: String, _ spoken: String, _ name: String, _ text: Binding<String>) -> some View {
        let saved = model.savedValue(name).map { "Saved " + Credentials.masked($0) } ?? ""
        return row(label) { SecureField(spoken, text: text, prompt: Text(saved)) }
    }

    /// A label in a fixed column and a bordered field after it, so every field's text starts at the
    /// same place (a grouped form would otherwise right-align it). The field keeps its own
    /// title as its accessibility name.
    private func row<Field: View>(_ label: String, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .frame(width: 92, alignment: .leading)
                .accessibilityHidden(true)
            field()
                .labelsHidden()
                .textFieldStyle(.roundedBorder)   // a visible box to type in
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var resourcePrompt: String {
        model.shellValue(Credentials.doubaoResourceID) ?? "seed-tts-2.0"
    }

    /// Save, one Test button per engine that uses these keys (both Doubao engines share one key,
    /// 0.8.0), and Remove; then any messages for them.
    private func actions(_ engine: EngineKind, tests: [(String, EngineKind)],
                         save: @escaping () -> Void) -> some View {
        var shown: [EngineKind] = [engine]
        for (_, tested) in tests where !shown.contains(tested) { shown.append(tested) }
        let messages = shown.compactMap { model.keyMessages[$0] }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Save", action: save)
                    .accessibilityLabel("Save \(engine.label) keys")
                ForEach(tests, id: \.1) { title, tested in
                    Button(title) { model.testKey(tested) }
                        .disabled(model.keySource(tested) == .none)
                        .accessibilityLabel("Test \(tested.label)")
                        .help("Speaks a short line with \(tested.label).")
                }
                Button("Remove Saved \(engine.provider) Key") { Task { await model.saveKeys(engine, [:]) } }
                    .disabled(model.keySource(engine) != .saved)
                    .help("Removes the \(engine.provider) key saved in Settings. Keys in your shell files are untouched.")
                Spacer()
            }
            ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(message.isError ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Saving

    private func saveDoubao() {
        let values = [
            Credentials.doubaoAPIKey: drafts.doubaoAPIKey,
            Credentials.doubaoResourceID: drafts.doubaoResourceID,
        ]
        guard Credentials.isComplete(.cloud, in: values) else {
            model.showKeyMessage(.cloud, "Enter the Doubao API key.", isError: true)
            return
        }
        Task {
            await model.saveKeys(.cloud, values)
            if model.keySource(.cloud) == .saved {
                drafts.doubaoAPIKey = ""
            }
        }
    }

    private func saveElevenLabs() {
        let values = [Credentials.elevenLabsAPIKey: drafts.elevenLabsAPIKey]
        guard Credentials.isComplete(.elevenlabs, in: values) else {
            model.showKeyMessage(.elevenlabs, "Enter the ElevenLabs API key.", isError: true)
            return
        }
        Task {
            await model.saveKeys(.elevenlabs, values)
            if model.keySource(.elevenlabs) == .saved {
                drafts.elevenLabsAPIKey = ""
                await model.checkElevenLabsVoices()
            }
        }
    }

    private func saveDeepSeek() {
        let values = [Credentials.deepSeekAPIKey: drafts.deepSeekAPIKey]
        guard Credentials.isComplete(.deepseek, in: values) else {
            model.showKeyMessage(.deepseek, "Enter the DeepSeek API key.", isError: true)
            return
        }
        Task {
            await model.saveKeys(.deepseek, values)
            if model.keySource(.deepseek) == .saved { drafts.deepSeekAPIKey = "" }
        }
    }
}

// MARK: - Voices

/// What's typed in each provider's "add a voice" field, and the last refusal. Kept here rather than
/// in view @State: the Command Line Tools toolchain lacks the SwiftUI macro plugin that @State needs.
final class VoiceDrafts: ObservableObject {
    static let shared = VoiceDrafts()
    @Published var text: [String: String] = [:]
    @Published var message: [String: String] = [:]
    /// The optional name typed for a new voice, per engine (0.9.0).
    @Published var newName: [String: String] = [:]
    /// A rename that was refused (a name already in use), by "engine/id", so the field keeps it.
    @Published var names: [String: String] = [:]
    /// Engines whose Add is looking up a voice.
    @Published var adding: Set<String> = []

    func binding(_ engine: EngineKind) -> Binding<String> {
        Binding(get: { self.text[engine.rawValue] ?? "" },
                set: { self.text[engine.rawValue] = $0; self.message[engine.rawValue] = nil })
    }

    func nameBinding(_ engine: EngineKind) -> Binding<String> {
        Binding(get: { self.newName[engine.rawValue] ?? "" },
                set: { self.newName[engine.rawValue] = $0; self.message[engine.rawValue] = nil })
    }
}

/// Voices: voice IDs saved per provider, offered in the window's Voice ID list.
struct VoicesSettings: View {
    @EnvironmentObject private var model: BoomModel
    @ObservedObject private var drafts = VoiceDrafts.shared

    var body: some View {
        Form {
            ForEach(Credentials.cloudEngines) { engine in
                Section {
                    ForEach(engine.builtInVoices, id: \.self) { id in
                        HStack {
                            nameAndID(model.voiceName(id, for: engine), id)
                            Spacer()
                            Text("Built-in")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.secondary.opacity(0.12)))
                                .help("Comes with Sonic Boom and can't be removed.")
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(model.voiceWithID(id, for: engine)), built-in \(engine.label) voice")
                    }
                    // Add comes before the saved voices, and a long list scrolls in place, so the
                    // field and its messages stay on screen however many voices are saved (0.8.0).
                    addRow(engine)
                    let saved = model.savedVoices(for: engine)
                    if saved.count > Self.rowsBeforeScrolling {
                        ScrollView {
                            VStack(spacing: 8) {
                                ForEach(saved, id: \.self) { savedRow($0, engine) }
                            }
                            .padding(.trailing, 12)
                        }
                        .frame(height: 220)
                        .accessibilityLabel("Saved \(engine.label) voices, \(saved.count)")
                    } else {
                        ForEach(saved, id: \.self) { savedRow($0, engine) }
                    }
                } header: {
                    Text(title(engine))
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if engine == .doubao {
                            Text(Doubao3Engine.voiceHint)
                                .font(.caption).foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(footer(engine))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .formStyle(.grouped)
        // A fixed height that scrolls, rather than one that grows with the lists and can run off
        // the screen (0.8.0).
        .frame(width: 540, height: 620)
        .task { await model.checkElevenLabsVoices() }
    }

    /// Past this many saved voices, the list scrolls inside its section.
    static let rowsBeforeScrolling = 6

    /// A voice's name, with its ID small underneath (selectable, for copying); just the ID when it
    /// has no name.
    private func nameAndID(_ name: String?, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let name { Text(name) }
            Text(id)
                .font(.system(name == nil ? .body : .caption, design: .monospaced))
                .foregroundStyle(name == nil ? Color.primary : Color.secondary)
                .textSelection(.enabled)
        }
    }

    /// A saved voice: its name (editable), its ID, and Remove.
    private func savedRow(_ id: String, _ engine: EngineKind) -> some View {
        let key = engine.rawValue + "/" + id
        let name = Binding<String>(
            get: { drafts.names[key] ?? model.voiceName(id, for: engine) ?? "" },
            set: { typed in
                if let refusal = model.renameVoice(id, to: typed, for: engine) {
                    drafts.names[key] = typed
                    drafts.message[engine.rawValue] = refusal
                } else {
                    drafts.names[key] = nil
                    drafts.message[engine.rawValue] = nil
                }
            })
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Name for \(id)", text: name, prompt: Text("Add a name"))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .help("The name shown instead of the ID in the window, Recent and boom --status.")
                Text(id)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            if let note = model.checkNote(id, for: engine) {
                Text(note.label)
                    .font(.caption)
                    .foregroundStyle(note.missing ? Color.orange : Color.secondary)
                    .help(note.help)
                    .accessibilityHint(note.help)
            }
            Button("Remove") {
                drafts.names[key] = nil
                // "That voice is already saved." no longer holds once it's gone (0.9.1, R2-06).
                drafts.message[engine.rawValue] = nil
                model.removeSavedVoice(id, for: engine)
            }
            .accessibilityLabel("Remove \(model.displayVoice(id, for: engine)) from \(engine.label) voices")
        }
    }

    private func title(_ engine: EngineKind) -> String {
        switch engine {
        case .doubao: return "Doubao"
        case .cloud: return "Doubao (legacy)"
        case .elevenlabs: return "ElevenLabs"
        default: return "DeepSeek"
        }
    }

    private func footer(_ engine: EngineKind) -> String {
        let common = "Every voice here is offered in the window's Voice list, by name. Built-in voices can't be removed."
        if engine == .elevenlabs {
            return "Paste a voice ID from your ElevenLabs account (My Voices); its name comes from ElevenLabs. Free accounts can't use Voice Library voices through the API. " + common
        }
        return "Give a voice a name to see it instead of its ID. " + common
    }

    private func addRow(_ engine: EngineKind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("New \(engine.label) voice ID", text: drafts.binding(engine),
                          prompt: Text("Paste a voice ID"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { add(engine) }
                if engine != .elevenlabs {
                    TextField("Name for the new \(engine.label) voice", text: drafts.nameBinding(engine),
                              prompt: Text("Name (optional)"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .onSubmit { add(engine) }
                }
                Button(drafts.adding.contains(engine.rawValue) ? "Adding…" : "Add") { add(engine) }
                    .disabled(drafts.adding.contains(engine.rawValue))
                    .accessibilityLabel("Add \(engine.label) voice")
            }
            if let message = drafts.message[engine.rawValue] {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func add(_ engine: EngineKind) {
        let typed = drafts.text[engine.rawValue] ?? ""
        let name = drafts.newName[engine.rawValue]
        drafts.adding.insert(engine.rawValue)
        Task {
            let result = await model.addVoice(typed, name: name, for: engine)
            drafts.adding.remove(engine.rawValue)
            if result.added {
                drafts.text[engine.rawValue] = ""
                drafts.newName[engine.rawValue] = ""
            }
            drafts.message[engine.rawValue] = result.message
        }
    }
}

/// Settings ▸ General: the boom command (0.7.0).
struct GeneralSettings: View {
    @EnvironmentObject private var model: BoomModel

    var body: some View {
        Form {
            boomSection
        }
        .formStyle(.grouped)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.refreshBoomLink() }
        .task { await model.refreshBoomOnPath() }
        // Back from Terminal, perhaps after running the command shown here.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshBoomLink()
            Task { await model.refreshBoomOnPath() }
        }
    }

    /// The boom command: its link, and the buttons that make, fix or remove it.
    private var boomSection: some View {
        Section {
            if model.isTemporaryLocation {
                Text(Distribution.moveToApplicationsMessage)
                    .font(.callout).foregroundStyle(.red)
            }
            HStack {
                Text(linkStatus)
                    .font(.callout)
                    .textSelection(.enabled)
                Spacer()
                switch model.boomLinkStatus {
                case .missing:
                    Button("Install") { Task { await model.installBoomCommand() } }
                        .disabled(model.isTemporaryLocation)
                case .otherCopy, .gone:
                    Button("Use This Copy") { Task { await model.installBoomCommand() } }
                        .disabled(model.isTemporaryLocation)
                        .help("Points boom at this Sonic Boom instead.")
                    Button("Remove") { model.removeBoomCommand() }
                case .installed:
                    Button("Remove") { model.removeBoomCommand() }
                        .help("Removes the boom link. The app stays.")
                case .foreign:
                    EmptyView()
                }
            }
            if model.boomLinkStatus == .installed, model.boomOnPath == false {
                VStack(alignment: .leading, spacing: 6) {
                    Text("~/.local/bin isn't on your shell's PATH. Run this once in Terminal, then open a new window:")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text(BoomLink.pathCommand)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Spacer()
                        Button("Copy") { model.copyPathCommand() }
                            .controlSize(.small)
                    }
                }
            }
            if let message = model.boomLinkMessage {
                Text(message)
                    .font(.callout).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("boom command")
        } footer: {
            Text("boom speaks from Terminal and agents: boom \"Done!\". It is a link at \(model.boomLinkPath) to this app.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var linkStatus: String {
        switch model.boomLinkStatus {
        case .installed: return "Installed at \(model.boomLinkPath)"
        case .missing: return "Not installed"
        case .otherCopy(let target): return "Points at another copy: \(target)"
        case .gone(let target): return "Points at a copy that's no longer there: \(target)"
        case .foreign: return "\(model.boomLinkPath) belongs to something else; left alone."
        }
    }
}

/// Settings ▸ Updates (0.8.0): the update check (0.5.1, moved from General) and the latest
/// releases' notes, like the changelog on GitHub.
struct UpdatesSettings: View {
    @EnvironmentObject private var model: BoomModel

    var body: some View {
        Form {
            Section {
                // Shows what's in effect: off while SONIC_BOOM_NO_UPDATE_CHECK is set, with the saved
                // choice kept for when it's removed (0.9.1, R2-11).
                Toggle("Check for updates once a day",
                       isOn: Binding(get: { model.updatesEnabled }, set: { model.checkForUpdates = $0 }))
                    .disabled(model.updatesOffByEnvironment)
                    .accessibilityLabel("Check for updates once a day")
                HStack {
                    Button("Check Now") { Task { await model.checkNowFromSettings() } }
                        .disabled(model.isCheckingForUpdates)
                    if model.isCheckingForUpdates {
                        ProgressView().controlSize(.small)
                    }
                    if let message = model.updateCheckMessage {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                if model.updatesInApp, let v = Updates.available(model.updateCache, current: model.currentVersion) {
                    HStack {
                        Button("Update Now") { Task { await model.updateNow() } }
                            .disabled(model.isUpdating || model.isTemporaryLocation)
                            .help("Downloads \(v), checks its signature, and restarts Sonic Boom.")
                        if model.isUpdating { ProgressView().controlSize(.small) }
                        Text(model.updateProgress ?? "Sonic Boom \(v) is available.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                } else if model.updatesInApp, let progress = model.updateProgress {
                    Text(progress).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                LabeledContent("Installed version", value: model.currentVersion)
                LabeledContent("Last checked", value: lastChecked)
            } header: {
                Text("Updates")
            } footer: {
                Text(footer)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            notesSection
        }
        .formStyle(.grouped)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .task { await model.loadReleaseNotes() }
    }

    private var notesSection: some View {
        Section {
            if model.releaseNotes.isEmpty {
                HStack {
                    if model.releaseNotesLoading { ProgressView().controlSize(.small) }
                    Text(model.releaseNotesError ?? (model.releaseNotesLoading ? "Loading…" : ""))
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(model.releaseNotes) { release in releaseView(release) }
                        Text("Showing the last \(model.releaseNotes.count) release\(model.releaseNotes.count == 1 ? "" : "s")")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: 300)
                if let error = model.releaseNotesError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }
            HStack {
                Spacer()
                Button("Refresh") { Task { await model.loadReleaseNotes(force: true) } }
                    .disabled(model.releaseNotesLoading)
                Button("Releases") { NSWorkspace.shared.open(URL(string: ReleaseNotes.releasesPage)!) }
                    .help("Opens the Releases page on GitHub.")
                Spacer()
            }
        } header: {
            Text("Release Notes")
        }
    }

    private func releaseView(_ release: ReleaseNotes.Release) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack { Divider() }
                Text(release.version + (release.version == model.currentVersion ? " (installed)" : ""))
                    .font(.headline).foregroundStyle(.secondary)
                    .fixedSize()
                VStack { Divider() }
            }
            ForEach(Array(ReleaseNotes.blocks(release.notes).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let text):
                    Text(text).font(.headline).padding(.top, 4)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                        Text(ReleaseNotes.inline(text)).fixedSize(horizontal: false, vertical: true)
                    }
                case .paragraph(let text):
                    Text(ReleaseNotes.inline(text)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
            .textSelection(.enabled)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sonic Boom \(release.version) release notes")
    }

    private var lastChecked: String {
        guard let date = model.updateCache.lastChecked else { return "Never" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private var footer: String {
        if model.updatesOffByEnvironment {
            return "Turned off by \(Updates.offVariable) in your environment. Check Now still works."
        }
        let how = model.updatesInApp
            ? "update with Update Now (or \(BoomModel.updateCommand) in Terminal)."
            : "this copy was built from source, so update it by running \(BoomModel.updateCommand) in Terminal."
        return "Sonic Boom asks GitHub for the latest release, nothing else is sent. When there's a newer one, "
            + "the window and boom tell you; " + how
    }
}
