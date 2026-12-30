// Settings ▸ About (0.11.0): the version, updates (0.5.1), the latest releases' notes (0.8.0), and
// where to get help. Took over from the Updates page.

import SwiftUI

extension BoomModel {
    /// Where updates stand, in one line.
    var updateStatus: String {
        if let updateProgress { return updateProgress }
        if let updateCheckMessage { return updateCheckMessage }
        if let v = Updates.available(updateCache, current: currentVersion) { return "Sonic Boom \(v) is available. \(howToUpdate)" }
        return updateCache.latestVersion == nil ? "Not checked yet." : "Sonic Boom \(currentVersion) is up to date."
    }
}

struct AboutSettings: View {
    @EnvironmentObject private var model: BoomModel

    static let repository = "https://github.com/frank1ebaby/SonicBoom"

    var body: some View {
        Form {
            updatesSection
            notesSection
            supportSection
        }
        .task { await model.loadReleaseNotes() }
    }

    /// The icon in its own colors, from its file. macOS's copy (applicationIconImage) follows the
    /// user's icon style, so it's gray in Clear.
    static let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        ?? NSApp.applicationIconImage!

    private var identity: some View {
        VStack(spacing: 4) {
            Image(nsImage: Self.icon)
                .resizable()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("Sonic Boom").font(.title.bold())
            Text("Version \(model.currentVersion) (\(build))").textSelection(.enabled)
            Text("Make your agents talk.").foregroundStyle(.secondary)
        }
        .font(.callout)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 18)
    }

    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }

    // MARK: Updates

    private var updatesSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.updateStatus)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Text("Last checked: \(lastChecked)").settingsNote()
                }
                Spacer()
                if model.isCheckingForUpdates || model.isUpdating { ProgressView().controlSize(.small) }
                if model.updatesInApp, let v = Updates.available(model.updateCache, current: model.currentVersion) {
                    Button("Update Now") { Task { await model.updateNow() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isUpdating || model.isTemporaryLocation)
                        .help("Downloads \(v), checks its signature, and restarts Sonic Boom.")
                }
                Button("Check Now") { Task { await model.checkNowFromSettings() } }
                    .disabled(model.isCheckingForUpdates)
            }
            // Shows what's in effect: off while SONIC_BOOM_NO_UPDATE_CHECK is set, with the saved
            // choice kept for when it's removed (0.9.1, R2-11).
            Toggle("Check for updates once a day",
                   isOn: Binding(get: { model.updatesEnabled }, set: { model.checkForUpdates = $0 }))
                .disabled(model.updatesOffByEnvironment)
                .accessibilityLabel("Check for updates once a day")
        } header: {
            VStack(alignment: .leading, spacing: 0) {
                identity
                Text("Updates")
            }
        } footer: {
            Text(updatesNote).settingsNote()
        }
    }

    private var lastChecked: String {
        guard let date = model.updateCache.lastChecked else { return "never" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private var updatesNote: String {
        if model.updatesOffByEnvironment {
            return "Turned off by \(Updates.offVariable) in your environment. Check Now still works."
        }
        let ask = "Sonic Boom asks GitHub for the latest release; nothing else is sent."
        return model.updatesInApp ? ask
            : ask + " This copy was built from source: update it by running \(BoomModel.updateCommand) in Terminal."
    }

    // MARK: Release notes

    private var notesSection: some View {
        Section {
            if !model.releaseNotes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(model.releaseNotes) { release in releaseView(release) }
                    }
                    .padding(.vertical, 4)
                    .padding(.trailing, 12)
                }
                .frame(height: 220)
            }
            HStack {
                if model.releaseNotesLoading { ProgressView().controlSize(.small) }
                if let error = model.releaseNotesError {
                    Text(error).font(.callout).foregroundStyle(.orange)
                } else {
                    Text(notesCount).settingsNote()
                }
                Spacer()
                Button("Refresh") { Task { await model.loadReleaseNotes(force: true) } }
                    .disabled(model.releaseNotesLoading)
                    .accessibilityLabel("Refresh release notes")
            }
        } header: {
            Text("Release Notes")
        }
    }

    private var notesCount: String {
        let count = model.releaseNotes.count
        if count == 0 { return model.releaseNotesLoading ? "Loading…" : "" }
        return "Showing the last \(count) release\(count == 1 ? "" : "s")"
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

    // MARK: Support

    private var supportSection: some View {
        Section {
            link("Report a bug or suggest a feature", Self.repository + "/issues")
            link("Source code and releases on GitHub", Self.repository)
        } header: {
            Text("Support")
        } footer: {
            Text("MIT License").settingsNote().frame(maxWidth: .infinity).padding(.top, 6)
        }
    }

    private func link(_ title: String, _ address: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button("View") { NSWorkspace.shared.open(URL(string: address)!) }
                .help("Opens \(address)")
                .accessibilityLabel("View: \(title)")
        }
    }
}
