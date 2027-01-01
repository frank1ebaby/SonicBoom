// The Settings window's frame (0.11.0): a sidebar on the left and the chosen page on the right, in
// one fixed size, so changing pages never resizes the window. Long pages scroll. The pages are in
// SettingsWindow.swift and AboutPage.swift.

import SwiftUI

/// The Settings pages, in sidebar order.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, providers, voices, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .providers: return "API Providers"
        case .voices: return "Voices"
        case .general: return "General"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .providers: return "key"
        case .voices: return "waveform"
        case .general: return "gearshape"
        case .about: return "info.circle"
        }
    }
}

extension BoomModel {
    /// Why a page needs a look, for the orange mark beside it in the sidebar.
    func settingsWarning(_ tab: SettingsTab) -> String? {
        switch tab {
        case .providers:
            return keySource(engine) == .none ? "No API key for \(engine.label)" : nil
        case .about:
            return Updates.available(updateCache, current: currentVersion).map { "Sonic Boom \($0) is available" }
        default:
            return nil
        }
    }
}

/// The Settings window (⌘,).
struct SettingsView: View {
    @EnvironmentObject private var model: BoomModel

    /// Without the title bar, which macOS adds to the height.
    static let size = CGSize(width: 780, height: 590)
    private static let sidebarWidth: CGFloat = 188
    /// Room for the window's close button, which sits on the sidebar.
    private static let titleBar: CGFloat = 44

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .ignoresSafeArea()   // up beside the close button
            page
                .formStyle(.grouped)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, -42)   // the first heading goes beside the close button, not below it
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .navigationTitle("Settings")   // the window's name; not shown (attachSettings)
        .toolbarBackground(.hidden, for: .windowToolbar)   // or a strip shows while the window isn't in front
        .background(WindowReader { model.attachSettings($0) })
    }

    @ViewBuilder private var page: some View {
        switch model.settingsTab {
        case .providers: ProvidersSettings()
        case .voices: VoicesSettings()
        case .general: GeneralSettings()
        case .about: AboutSettings()
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            // A list, so the arrow keys work. Nothing selected isn't a page: keep the last one.
            List(selection: Binding<SettingsTab?>(get: { model.settingsTab }, set: { if let tab = $0 { model.settingsTab = tab } })) {
                ForEach(SettingsTab.allCases) { tab in
                    row(tab).tag(tab)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .accessibilityLabel("Settings pages")
            Text("v\(model.currentVersion)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .padding(.bottom, 14)
                .accessibilityLabel("Sonic Boom version \(model.currentVersion)")
        }
        .padding(.top, Self.titleBar)
        .frame(width: Self.sidebarWidth)
        .modifier(SidebarPanel())
        .padding(8)
    }

    private func row(_ tab: SettingsTab) -> some View {
        HStack(spacing: 8) {
            Label(tab.title, systemImage: tab.symbol)   // macOS colors the icon, also when selected
            if let warning = model.settingsWarning(tab) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(warning)
                    .accessibilityLabel(warning)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 28)
    }
}

/// The sidebar's panel: glass on macOS 26 and later, the standard sidebar material before.
private struct SidebarPanel: ViewModifier {
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    func body(content: Content) -> some View {
        #if compiler(>=6.2)   // older tools don't know glassEffect
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            plain(content)
        }
        #else
        plain(content)
        #endif
    }

    private func plain(_ content: Content) -> some View {
        content
            .background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.1)))
    }
}

extension View {
    /// Small explanations under a card, the same on every Settings page.
    func settingsNote() -> some View {
        font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
