// The Sonic Boom window: a multi-line text box to speak from, voice settings, recent messages and
// a status bar.
//
// Built for two kinds of users: people, and AI agents driving the Mac through accessibility and
// screenshots. So every control has plain visible text that matches its accessibility name (no
// hidden labels), and nothing important lives only in a hover tooltip. The one icon-only button,
// "?", has an accessibility name and opens its explanation as text.

import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: BoomModel

    var body: some View {
        Group {
            if model.compact { compactView } else { full }
        }
        .background(WindowReader { model.attach($0) })
    }

    private var full: some View {
        VStack(spacing: 0) {
            composer
            Divider()
            voiceSettings
            Divider()
            history
            Divider()
            if let version = model.updateBarVersion {
                updateBar(version)
                Divider()
            }
            statusBar
        }
        // Wide enough for the Voice row: label, 313 pt Voice ID, its "?", and Mute (0.4.0).
        .frame(minWidth: 544, minHeight: 460)
    }

    // MARK: Compact and Pin

    /// Just the text box, Speak and Expand: small enough to float above everything.
    private var compactView: some View {
        VStack(spacing: 8) {
            speakBox
                .frame(minHeight: 60, maxHeight: .infinity)
            HStack(spacing: 10) {
                statusLine   // also says "Muted…" when muted
                Spacer(minLength: 4)
                Button { model.compact = false } label: {
                    Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel("Expand")
                .help("Back to the full window, which stops floating above other apps.")
                speakButton
            }
        }
        .padding(10)
        .frame(minWidth: 300, minHeight: 120)
    }

    private var compactExplanation: String {
        "Compact and Pin shrinks Sonic Boom to just the text box and pins it above other windows on every desktop, so you or an agent can reach it while working in other apps. Apps in full screen cover it. Press Expand to bring back the full window."
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            speakBox
                .frame(minHeight: 110, idealHeight: 140, maxHeight: 220)

            HStack(spacing: 10) {
                Picker("Engine", selection: $model.engine) {
                    ForEach(EngineKind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .accessibilityLabel("Voice engine")
                Spacer()
                characterCount
                Button("Stop speaking") { model.controller.stop() }
                    .disabled(!model.isSpeaking)
                    .accessibilityLabel("Stop speaking")
                speakButton
            }
        }
        .padding(16)
    }

    private var speakButton: some View {
        Button("Speak", action: send)
            .buttonStyle(.borderedProminent)
            .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Speak")
    }

    /// The text box with its placeholder; shared by the full and compact layouts.
    private var speakBox: some View {
        SpeakBox(text: $model.draft, focusRequest: model.focusRequest, onSubmit: send)
            .overlay(alignment: .topLeading) {
                if model.draft.isEmpty {
                    Text("Type and press Enter \u{21A9}\u{FE0E} to speak")
                    .font(.system(size: 14))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .allowsHitTesting(false)
                    // Decoration: agents must reach the text box under it, which carries the same
                    // hint in its accessibility help.
                    .accessibilityHidden(true)
                }
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.35)))
    }

    private var characterCount: some View {
        let count = model.draft.count
        let limit = SpeechController.maxCharacters
        let over = count > limit
        return Text("\(count) / \(limit)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(over ? Color.orange : Color.secondary)
            .accessibilityLabel(over ? "\(count) of \(limit) characters, too long: a short notice will be read"
                                     : "\(count) of \(limit) characters")
    }

    // MARK: Voice settings

    /// Voice for the chosen engine, Mute, and one note line (mute state, length warning, or where the
    /// text goes).
    private var voiceSettings: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if model.engine == .say {
                    sayVoicePicker
                } else {
                    Text("Voice").fixedSize()
                    HStack(spacing: 6) {
                        // Shows voices by name (0.9.0); what's typed may be a name or an ID, and
                        // the model keeps the ID.
                        VoiceComboBox(text: voiceText,
                                      choices: model.voiceChoices(for: model.engine).map { model.displayVoice($0, for: model.engine) },
                                      owner: model.engine.rawValue)
                            // Fixed: the width it had at the window's old minimum size. A wider
                            // window widens the gap before Mute, not the field.
                            .frame(width: 313)
                        voiceHelpButton
                    }
                }
                Spacer(minLength: 12)
                Toggle("Mute", isOn: $model.muted)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize()
                    .layoutPriority(1)
                    .accessibilityLabel("Mute")
            }
            note
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// The Voice field's text: the chosen voice's name (or its ID); typing a name or an ID sets it.
    private var voiceText: Binding<String> {
        Binding(get: { model.displayVoice(model.voice, for: model.engine) },
                set: { model.voice = model.resolveVoice($0, for: model.engine) })
    }

    private var voiceHelp: String {
        let engine = model.engine
        let base = "The voice \(engine.label) speaks with. Default: \(model.voiceWithID(engine.defaultVoice, for: engine)). Pick one from the list, or paste a voice ID; add and name voices in Settings ▸ Voices."
        let current = model.voiceName(model.voice, for: engine) != nil ? "\n\nVoice ID in use: \(model.voice)" : ""
        switch engine {
        case .doubao: return base + current + "\n\n" + Doubao3Engine.voiceHint
        case .cloud: return base + current + "\n\n" + Doubao3Engine.legacyHint
        case .elevenlabs: return base + current + "\n\nUse a voice from your own ElevenLabs account (My Voices). Free accounts can't use Voice Library voices through the API. The model is chosen in Settings ▸ TTS API Providers."
        default: return base + current
        }
    }

    private var voiceHelpButton: some View {
        Button { model.showVoiceHelp.toggle() } label: {
            Image(systemName: "questionmark.circle")
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("About Voice")
        .help("What a voice ID is, and this provider's default.")
        .popover(isPresented: $model.showVoiceHelp, arrowEdge: .top) {
            Text(voiceHelp)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(14)
                .accessibilityLabel(voiceHelp)
        }
    }

    private var note: some View {
        let count = model.draft.count, limit = SpeechController.maxCharacters
        let (text, warn): (String, Bool) =
            model.muted ? ("Muted: nothing will be spoken until Mute is turned off.", true)
            : model.keySource(model.engine) == .none
                ? ("No \(model.engine.label) key yet: add one in Settings (⌘,). Until then the macOS built-in voice speaks.", true)
            : model.engine != .say && model.voice.trimmingCharacters(in: .whitespaces).isEmpty
                ? ("Enter a voice ID: pick one from the list or type it.", true)
            : count > limit ? ("Too long: over \(limit) characters, so a short notice will be read instead.", true)
            : (model.engine.note + (model.engine == .say ? "" : " · falls back to the macOS built-in voice if it fails"), false)
        return Text(text)
            .font(.caption)
            .foregroundStyle(warn ? Color.orange : Color.secondary)
    }

    /// Installed macOS voices, by language; "System default" first.
    private var sayVoicePicker: some View {
        Picker("Voice", selection: $model.voice) {
            Text("System default").tag("")
            if !model.voice.isEmpty && !model.isInstalledSayVoice(model.voice) {
                // While the list loads, show the saved name as is.
                Text(model.sayVoiceSections.isEmpty ? model.voice : "\(model.voice) (not installed)").tag(model.voice)
            }
            ForEach(model.sayVoiceSections) { section in
                Section(section.title) {
                    ForEach(section.voices) { Text($0.name).tag($0.name) }
                }
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .accessibilityLabel("macOS voice")
    }

    // MARK: History

    private var history: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("RECENT")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear history") { model.clearHistory() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(model.lines.isEmpty)
                    .accessibilityLabel("Clear history")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)

            if model.lines.isEmpty {
                Text("Nothing spoken yet. The last \(BoomModel.historyLimit) messages appear here until the app quits.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(16)
                    .accessibilityLabel("Recently spoken")
            } else {
                List(model.lines) { HistoryRow(line: $0) }
                    .listStyle(.inset)
                    .accessibilityLabel("Recently spoken")
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Status bar

    /// Coloured dot and status text; shared by the full status bar and the compact window.
    /// Red for an error, yellow while muted, blue while speaking, green when ready.
    private var statusColor: Color {
        if model.statusIsError { return .red }
        if model.statusIsWarning { return .orange }
        if model.muted { return .yellow }
        return model.isSpeaking ? .accentColor : .green
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
            Text(model.status)
                .font(.caption)
                .foregroundStyle(model.statusIsError ? Color.red : model.statusIsWarning ? Color.orange : Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(model.status)
                .accessibilityLabel("Status")
                .accessibilityValue(model.status)
        }
    }

    /// A newer release (0.5.1): how to get it, in the full window only.
    private func updateBar(_ version: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            if model.updatesInApp {
                Text(model.isUpdating ? (model.updateProgress ?? "Updating…") : "Sonic Boom \(version) is available.")
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Button("Update Now") { Task { await model.updateNow() } }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(model.isUpdating)
                    .help("Downloads \(version), checks its signature, and restarts Sonic Boom.")
            } else {
                Text("Sonic Boom \(version) is available. Run:")
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(BoomModel.updateCommand)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .fixedSize()
                Spacer(minLength: 4)
                Button("Copy command") { model.copyUpdateCommand() }
                    .controlSize(.small)
                    .fixedSize()
                    .help("Copies \(BoomModel.updateCommand) to paste into Terminal.")
            }
            // Not "Later": this hides the bar for this version, unlike the alert's Not Now (0.9.1, R2-12).
            Button("Skip This Version") { model.dismissUpdateBar() }
                .controlSize(.small)
                .fixedSize()
                .help("Hide this until a newer version comes out. Check for Updates… still offers it.")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Update available")
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            statusLine
            Spacer()
            Button { model.compact = true } label: {
                Label("Compact and Pin", systemImage: "pip.enter")
            }
            .controlSize(.small)
            .fixedSize()
            .layoutPriority(1)
            .accessibilityLabel("Compact and Pin")
            .help("Shrink to just the text box, floating above other apps.")
            Button { model.showCompactHelp.toggle() } label: {
                Image(systemName: "questionmark.circle")
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .accessibilityLabel("About Compact and Pin")
            .popover(isPresented: $model.showCompactHelp, arrowEdge: .top) {
                Text(compactExplanation)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 280, alignment: .leading)
                    .padding(14)
                    .accessibilityLabel(compactExplanation)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func send() {
        let text = model.draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // Without a voice ID nothing is spoken: keep the text so it can be sent once one is set.
        if model.speak(text) != "no-voice" { model.draft = "" }
        model.requestFocus()
    }
}

struct HistoryRow: View {
    @EnvironmentObject private var model: BoomModel
    let line: SpokenLine

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(line.text)
                    .lineLimit(2)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(line.date, format: .dateTime.hour().minute())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(line.status.label).foregroundStyle(problem ? color : Color.secondary)
                Text("·").foregroundStyle(.tertiary)
                Text(line.engine.label).foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
                Text(model.displayVoice(line.voice, for: line.engine)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(line.voice)
                if line.fromCLI {
                    Text(line.from.map { "boom · \($0)" } ?? "boom")
                        .lineLimit(1)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            if let reason = line.status.reason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(color)
                    .lineLimit(2)
            }
            if line.tooLong {
                Text("Over \(SpeechController.maxCharacters) characters: only “\(SpeechController.tooLongNotice)” was read.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 3)
    }

    private var problem: Bool {
        switch line.status {
        case .failed, .fellBack, .muted: return true
        default: return false
        }
    }

    /// Red for a failure or mute; orange when the macOS voice spoke instead (it was heard).
    private var color: Color {
        if case .fellBack = line.status { return .orange }
        if problem { return .red }
        if line.status == .speaking { return .accentColor }
        if line.status == .interrupted { return .secondary }
        return .green
    }
}

/// Multi-line text box. Return calls `onSubmit`; Shift+Return (or Option+Return) inserts a line
/// break. Text set through accessibility (how agents type) is taken as is, line breaks included.
struct SpeakBox: NSViewRepresentable {
    @Binding var text: String
    /// Changes whenever the box should take keyboard focus.
    let focusRequest: Int
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let textView = scroll.documentView as! NSTextView
        textView.delegate = context.coordinator
        textView.font = .systemFont(ofSize: 14)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = NSSize(width: 8, height: 9)
        textView.setAccessibilityLabel("Text to speak")
        textView.setAccessibilityPlaceholderValue("Type and press Enter to speak")
        textView.setAccessibilityHelp("Type and press Enter to speak.")
        textView.string = text
        context.coordinator.textView = textView
        context.coordinator.addHint(to: textView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        if textView.string != text {
            textView.string = text
            context.coordinator.updateHintSoon()
        }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SpeakBox
        weak var textView: NSTextView?
        var lastFocusRequest = -1

        init(_ parent: SpeakBox) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            updateHintSoon()
        }

        // MARK: Trailing hint

        /// "Press Enter ↩ to speak" in gray, right after the last typed character, so the hint never
        /// disappears while typing. A subview of the text view, so it scrolls with the text.
        private var hint: TrailingHint?
        private var frameObserver: NSObjectProtocol?

        func addHint(to textView: NSTextView) {
            let hint = TrailingHint(text: "Press Enter \u{21A9}\u{FE0E} to speak", font: textView.font ?? .systemFont(ofSize: 14))
            hint.isHidden = true
            textView.addSubview(hint)
            self.hint = hint
            textView.postsFrameChangedNotifications = true
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: textView, queue: .main
            ) { [weak self] _ in self?.updateHint() }
            updateHintSoon()
        }

        deinit {
            if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        }

        /// After the text has been laid out.
        func updateHintSoon() {
            DispatchQueue.main.async { [weak self] in self?.updateHint() }
        }

        private func updateHint() {
            guard let textView, let hint else { return }
            // Empty: the placeholder shows the hint instead.
            guard !textView.string.isEmpty, let window = textView.window else {
                hint.isHidden = true
                return
            }
            let end = NSRange(location: (textView.string as NSString).length, length: 0)
            let onScreen = textView.firstRect(forCharacterRange: end, actualRange: nil)
            guard onScreen != .zero else { hint.isHidden = true; return }
            let caret = textView.convert(window.convertFromScreen(onScreen), from: nil)
            let size = hint.size
            let gap: CGFloat = 6
            let lineStart = textView.textContainerInset.width + (textView.textContainer?.lineFragmentPadding ?? 5)
            let rightEdge = textView.bounds.width - textView.textContainerInset.width
            var origin = NSPoint(x: caret.maxX + gap, y: caret.midY - size.height / 2)
            if origin.x + size.width > rightEdge {   // no room on this line: start the next one
                origin = NSPoint(x: lineStart, y: caret.maxY + (caret.height - size.height) / 2)
            }
            hint.frame = NSRect(origin: origin, size: size)
            hint.isHidden = false
        }

        /// True while we insert a line break ourselves (Shift+Return).
        private var insertingOwnNewline = false

        /// Return from the keyboard.
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) || flags.contains(.option) {
                insertingOwnNewline = true
                textView.insertText("\n", replacementRange: textView.selectedRange())
                insertingOwnNewline = false
            } else {
                submit(textView)
            }
            return true
        }

        /// Return from an agent: computer-use tools press Return on a text area by inserting a single
        /// "\n" through accessibility instead of sending a key press. Treat that as Return too.
        /// Longer text that contains line breaks is inserted normally.
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange,
                      replacementString text: String?) -> Bool {
            guard text == "\n" || text == "\r", !insertingOwnNewline else { return true }
            let event = NSApp.currentEvent
            let fromKeyboard = event?.type == .keyDown && (event?.modifierFlags.contains(.shift) == true
                                                            || event?.modifierFlags.contains(.option) == true)
            if fromKeyboard { return true }
            DispatchQueue.main.async { [weak self] in self?.submit(textView) }
            return false
        }

        private func submit(_ textView: NSTextView) {
            parent.text = textView.string
            parent.onSubmit()
        }
    }
}

/// Gray hint text and nothing else: no border, background or focus ring. Never takes clicks, so
/// clicking where it sits still places the caret, and is hidden from accessibility (the text box's
/// help says the same).
final class TrailingHint: NSView {
    private let text: NSAttributedString

    init(text: String, font: NSFont) {
        self.text = NSAttributedString(string: text, attributes: [.font: font,
                                                                   .foregroundColor: NSColor.tertiaryLabelColor])
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    var size: NSSize {
        let s = text.size()
        return NSSize(width: ceil(s.width), height: ceil(s.height))
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { text.draw(at: .zero) }
}

/// The Voice ID field: type any voice ID, or open the list to pick one of the voices in
/// Settings ▸ Voices (built-in ones first). A native combo box, so agents see one "Voice ID" combo
/// box they can type into.
struct VoiceComboBox: NSViewRepresentable {
    @Binding var text: String
    let choices: [String]
    /// Which engine the field belongs to. When it changes, the field shows the new engine's voice
    /// even while it's being edited (0.8.0: the old engine's text used to stay).
    let owner: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSComboBox {
        let box = NSComboBox()
        box.completes = false   // typing must not jump to a listed voice
        box.isEditable = true
        box.hasVerticalScroller = true
        box.numberOfVisibleItems = 10
        box.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize(for: .regular) - 1, weight: .regular)
        box.delegate = context.coordinator
        box.setAccessibilityLabel("Voice")
        box.toolTip = "Pick a voice, or paste a voice ID. Add and name voices in Settings ▸ Voices."
        box.placeholderString = "Pick a voice or paste an ID"
        update(box)
        return box
    }

    func updateNSView(_ box: NSComboBox, context: Context) {
        context.coordinator.parent = self
        update(box, coordinator: context.coordinator)
    }

    private func update(_ box: NSComboBox, coordinator: Coordinator? = nil) {
        if (box.objectValues as? [String]) != choices {
            box.removeAllItems()
            box.addItems(withObjectValues: choices)
        }
        if let coordinator, coordinator.owner != owner {
            // Another engine: drop any edit in progress (it belonged to the old engine, and was
            // already saved for it as it was typed), then show this engine's voice.
            coordinator.owner = owner
            if box.currentEditor() != nil { box.abortEditing() }
            box.stringValue = text
            return
        }
        // Don't fight the person typing.
        if box.currentEditor() == nil, box.stringValue != text { box.stringValue = text }
    }

    final class Coordinator: NSObject, NSComboBoxDelegate {
        var parent: VoiceComboBox
        var owner: String
        init(_ parent: VoiceComboBox) {
            self.parent = parent
            owner = parent.owner
        }

        /// Leaving the field shows what's in use, in case the two drifted apart while typing.
        func controlTextDidEndEditing(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox, box.stringValue != parent.text else { return }
            box.stringValue = parent.text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox else { return }
            parent.text = box.stringValue
            // Typing means a new ID: close the list so it doesn't cover the row. Only the cell
            // reports and closes the list; the control's own accessibility calls do nothing.
            if let cell = box.cell, cell.isAccessibilityExpanded() { cell.setAccessibilityExpanded(false) }
        }

        func comboBoxSelectionDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox, box.indexOfSelectedItem >= 0,
                  let picked = box.objectValueOfSelectedItem as? String else { return }
            let value = picked
            // The box writes the item's text after this call; set ours once it has.
            DispatchQueue.main.async { [weak self] in
                // Deselect, so picking the same item again still fills the field.
                box.deselectItem(at: box.indexOfSelectedItem)
                box.stringValue = value
                self?.parent.text = value
            }
        }
    }
}
