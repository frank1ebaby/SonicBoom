// The top of the menu bar icon's menu (0.11.0): what Sonic Boom is doing, with a Stop button while
// anyone speaks, and the Mute switch. Ordinary menu items follow below (MenuBarIcon.swift). Both
// views follow the model, so an open menu changes as messages start and end.

import AppKit
import SwiftUI

/// What the top of the menu says.
struct MenuStatus: Equatable {
    struct Speaker: Equatable, Identifiable {
        let id: UUID
        let name: String
        let detail: String
    }
    enum Tone { case normal, warning, error }

    var title: String
    var tone = Tone.normal
    /// Lines under the title: the engine and voice, then which agent sent it.
    var details: [String] = []
    /// Who is speaking, when it's more than one.
    var speakers: [Speaker] = []
    var moreSpeakers = 0

    static let speakersShown = 3
}

extension BoomModel {
    var menuStatus: MenuStatus {
        if speaking.count > 1 {
            let shown = speaking.suffix(MenuStatus.speakersShown)
            return MenuStatus(title: "\(speaking.count) speaking at once",
                              speakers: shown.map { .init(id: $0.id, name: $0.from ?? ($0.fromCLI ? "boom" : "Sonic Boom window"),
                                                          detail: engineAndVoice($0.engine, $0.voice)) },
                              moreSpeakers: speaking.count - shown.count)
        }
        if let line = speaking.first {
            var details = [engineAndVoice(line.engine, line.voice)]
            if line.fromCLI { details.append(line.from.map { "boom · \($0)" } ?? "boom") }
            return MenuStatus(title: "Speaking", details: details)
        }
        let details = [engineAndVoice(engine, voice)]
        if muted { return MenuStatus(title: "Muted", details: details) }
        // "Engine Ready", or the last problem, as in the window.
        return MenuStatus(title: status.hasSuffix(".") ? String(status.dropLast()) : status,
                          tone: statusIsError ? .error : statusIsWarning ? .warning : .normal, details: details)
    }

    /// "DeepSeek · Stella": the voice by name when it has one. Without a key, what will really be heard.
    private func engineAndVoice(_ engine: EngineKind, _ voice: String) -> String {
        if keySource(engine) == .none { return "macOS built-in voice · no \(engine.label) key" }
        if engine == .say, voice.isEmpty || voice == "system voice" { return engine.label }
        return "\(engine.label) · \(displayVoice(voice.isEmpty ? engine.defaultVoice : voice, for: engine))"
    }
}

/// Where the menu's own text starts, so the views above it line up.
enum MenuPanel {
    static let width: CGFloat = 270
    static let inset: CGFloat = 16
}

struct MenuStatusView: View {
    @ObservedObject var model: BoomModel

    var body: some View {
        let status = model.menuStatus
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(status.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(status.tone == .error ? Color.red : status.tone == .warning ? .orange : .primary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(status.details, id: \.self) { detail($0) }
                }
                Spacer(minLength: 0)
                if model.isSpeaking { stopButton }
            }
            ForEach(status.speakers) { speaker in
                VStack(alignment: .leading, spacing: 1) {
                    Text(speaker.name).font(.system(size: 12)).lineLimit(1)
                    detail(speaker.detail)
                }
                .accessibilityElement(children: .combine)
            }
            if status.moreSpeakers > 0 { detail("and \(status.moreSpeakers) more") }
        }
        .padding(.horizontal, MenuPanel.inset)
        .padding(.vertical, 5)
        .frame(width: MenuPanel.width, alignment: .leading)
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }

    private var stopButton: some View {
        Button { model.controller.stop() } label: {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2).fill(Color.red).frame(width: 8, height: 8)
                Text("Stop").font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop speaking")
    }
}

struct MenuMuteView: View {
    @ObservedObject var model: BoomModel

    var body: some View {
        HStack {
            Text("Mute").font(.system(size: 13)).accessibilityHidden(true)   // the switch says it
            Spacer()
            Toggle("Mute", isOn: $model.muted)
                .toggleStyle(MenuSwitch())
                .accessibilityLabel("Mute")
        }
        .padding(.horizontal, MenuPanel.inset)
        .padding(.vertical, 3)
        .frame(width: MenuPanel.width)
    }
}

/// A switch that is blue when on. macOS's own turns gray in a window that isn't the active one, and
/// a menu never is.
private struct MenuSwitch: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? Color(nsColor: .controlAccentColor) : Color.primary.opacity(0.18))
                .frame(width: 36, height: 20)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(.white).frame(width: 21, height: 16).padding(2)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}
