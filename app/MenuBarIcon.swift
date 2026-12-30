// Sonic Boom in the menu bar (0.11.0). Closing the window leaves the app running, ready for `boom`;
// this icon shows that it's there and what it's doing: bars at rest when idle, bouncing while
// anyone speaks, a slash when muted. Its menu says what's going on (MenuBarPanel.swift) and has the
// few things to reach without the window.

import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuBarIcon: NSObject {
    private let model: BoomModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusView: NSHostingView<MenuStatusView>
    private var watching: Set<AnyCancellable> = []
    private var state: MenuBarMark.State?

    init(model: BoomModel) {
        self.model = model
        statusView = NSHostingView(rootView: MenuStatusView(model: model))
        super.init()
        let menu = NSMenu()
        menu.showsStateColumn = false
        menu.items = [
            Self.entry("Status", statusView), .separator(),
            Self.entry("Mute", NSHostingView(rootView: MenuMuteView(model: model))), .separator(),
            NSMenuItem(title: "Open Sonic Boom", action: #selector(openWindow), keyEquivalent: ""),
            NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","),
            .separator(),
            NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"),
        ]
        for entry in menu.items {
            entry.target = self
            // macOS puts a gear beside "Settings…" by itself. Set by name: the property is new in
            // macOS 27, and naming it would stop the app from building with older tools.
            if entry.responds(to: Selector(("setPreferredImageVisibility:"))) {
                entry.setValue(2, forKey: "preferredImageVisibility")   // hidden
            }
        }
        item.menu = menu

        // Published values arrive before the property changes, so use the ones handed over.
        model.$muted.combineLatest(model.$speaking.map { !$0.isEmpty })
            .map { muted, speaking in muted ? .muted : speaking ? .speaking : .idle }
            .removeDuplicates()
            .sink { [weak self] state in self?.show(state) }
            .store(in: &watching)
        // The status takes more lines while agents speak; the open menu makes room for them.
        model.objectWillChange
            .receive(on: DispatchQueue.main)   // once the change is in
            .sink { [weak self] _ in self?.fitStatus() }
            .store(in: &watching)
        // Reduce Motion can be switched while a message plays.
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak self] _ in if let self, let state = self.state { self.show(state) } }
            .store(in: &watching)
    }

    /// A menu item that is one of our views.
    private static func entry(_ title: String, _ view: NSView) -> NSMenuItem {
        view.setFrameSize(view.fittingSize)
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.view = view
        return entry
    }

    private func fitStatus() {
        let size = statusView.fittingSize
        if statusView.frame.size != size { statusView.setFrameSize(size) }
    }

    private func show(_ state: MenuBarMark.State) {
        self.state = state
        item.button?.layer?.mask = nil
        switch state {
        case .idle: draw(MenuBarMark.image(), "Sonic Boom, idle")
        case .muted: draw(MenuBarMark.image(muted: true), "Sonic Boom, muted")
        case .speaking:
            let bouncing = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && bounce()
            draw(MenuBarMark.image(bars: bouncing ? [] : MenuBarMark.still), "Sonic Boom, speaking")
        }
    }

    private func draw(_ image: NSImage, _ description: String) {
        item.button?.image = image
        item.button?.setAccessibilityLabel(description)
    }

    /// Cuts the bouncing bars out of a plain bubble with an animated mask, which macOS plays by itself.
    /// Changing the button's image for every frame instead took 15% of a processor core on macOS 27,
    /// for as long as anyone spoke; this takes none. False if it can't be done.
    private func bounce() -> Bool {
        guard let button = item.button else { return false }
        button.wantsLayer = true
        guard let layer = button.layer, let first = Self.bars.first else { return false }
        let mask = CALayer()
        mask.frame = CGRect(x: (button.bounds.width - MenuBarMark.size.width) / 2,
                            y: (button.bounds.height - MenuBarMark.size.height) / 2,
                            width: MenuBarMark.size.width, height: MenuBarMark.size.height)
        mask.contents = first
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = Self.bars
        animation.calculationMode = .discrete
        animation.duration = MenuBarMark.loop
        animation.repeatCount = .infinity
        mask.add(animation, forKey: "bounce")
        layer.mask = mask
        return true
    }

    private static let bars = MenuBarMark.bouncingMasks(perSecond: 20)

    // MARK: Menu

    @objc private func openWindow() { model.showWindow() }
    @objc private func openSettings() { model.openSettings(model.settingsTab) }
    @objc private func quit() { NSApp.terminate(nil) }
}
