// Alerts that don't stop the app (0.9.1, R2-13). NSAlert.runModal() ran a modal loop in which the
// main queue isn't served, so every `boom` call timed out ("didn't answer") while an alert was
// open, including the launch-time "Install the boom command?" offer. An AlertWindow shows the
// same NSAlert as an ordinary floating window and waits for a button without blocking anything.

import AppKit

@MainActor
final class AlertWindow: NSObject {
    private let alert: NSAlert
    private var continuation: CheckedContinuation<NSApplication.ModalResponse, Never>?
    /// Alerts on screen, kept alive until answered.
    private static var open: [AlertWindow] = []

    init(_ alert: NSAlert) {
        self.alert = alert
    }

    /// Shows the alert and returns the button pressed, like runModal(): first button = .alertFirstButtonReturn.
    func answer() async -> NSApplication.ModalResponse {
        if alert.buttons.isEmpty { alert.addButton(withTitle: "OK") }
        for (index, button) in alert.buttons.enumerated() {
            button.tag = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index
            button.target = self
            button.action = #selector(pressed(_:))
        }
        alert.layout()
        let window = alert.window
        window.level = .modalPanel   // above Sonic Boom's floating compact window
        window.center()
        Self.open.append(self)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return await withCheckedContinuation { continuation = $0 }
    }

    @objc private func pressed(_ sender: NSButton) {
        alert.window.orderOut(nil)
        Self.open.removeAll { $0 === self }
        continuation?.resume(returning: NSApplication.ModalResponse(rawValue: sender.tag))
        continuation = nil
    }
}
