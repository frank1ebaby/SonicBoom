// The app's side of the `boom` command (0.7.0): offer to install it once on first launch, and
// Settings ▸ General's Install / Remove / Use This Copy. The link rules are in Distribution.swift.
//
// A downloaded copy has no install script, so this is how its `boom` command gets made. A self-built
// copy gets it from install.sh, so it is already there and the offer never shows.

import AppKit

extension BoomModel {
    /// This running copy: …/Sonic Boom.app.
    var appURL: URL { Bundle.main.bundleURL }

    /// The home folder the link goes in (HOME, so tests can use a stand-in).
    var linkHome: String {
        ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
    }

    var boomLinkPath: String { "~/.local/bin/boom" }

    var isTemporaryLocation: Bool { Distribution.isTemporaryLocation(appURL) }

    /// Finds out whether a new Terminal window would find `boom`. Asked again each time it matters,
    /// so the advice goes away once it's followed (0.10.1, R3-01).
    func refreshBoomOnPath() async {
        let path = await Self.offMain { ShellEnvironment.newWindowPath() }
        boomOnPath = path.map { BoomLink.isOnPath($0, home: linkHome) }
    }

    /// Looks at the link again. A change made outside Sonic Boom clears the last action's message,
    /// so an old "Removed …" never sits beside a newer state (0.8.0).
    func refreshBoomLink(keepMessage: Bool = false) {
        let status = BoomLink.status(app: appURL, home: linkHome)
        if !keepMessage, status != boomLinkStatus { boomLinkMessage = nil }
        boomLinkStatus = status
    }

    func installBoomCommand() async {
        let result = BoomLink.install(app: appURL, home: linkHome)
        if case .failure(let error) = result { boomLinkMessage = "\(error)" } else { boomLinkMessage = nil }
        refreshBoomLink(keepMessage: true)
        guard case .success = result else { return }
        await refreshBoomOnPath()
        // If it wouldn't be found, Settings shows what to run instead.
        if boomLinkStatus == .installed, boomOnPath == true {
            boomLinkMessage = "Installed. Try boom \"hello\" in a new Terminal window."
        }
    }

    func removeBoomCommand() {
        switch BoomLink.remove(app: appURL, home: linkHome) {
        case .success: boomLinkMessage = "Removed \(boomLinkPath)."
        case .failure(let error): boomLinkMessage = "\(error)"
        }
        refreshBoomLink(keepMessage: true)
    }

    func copyPathCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(BoomLink.pathCommand, forType: .string)
    }

    /// On launch: ask once whether to install `boom` ("Not Now" is final; Settings has it later).
    func offerBoomCommandIfNeeded() async {
        // A test setup (custom home folder) never gets a modal alert.
        guard ProcessInfo.processInfo.environment["SONIC_BOOM_HOME"] == nil else { return }
        await waitUntilReady()
        refreshBoomLink()
        if isTemporaryLocation {
            try? await Task.sleep(nanoseconds: 800_000_000)   // let the window show first
            let alert = NSAlert()
            alert.messageText = "Move Sonic Boom to your Applications folder"
            alert.informativeText = "Sonic Boom is running from a temporary location, so the boom command "
                + "and updates can't work. Drag Sonic Boom into Applications, then open it again from there."
            await Self.show(alert)
            return
        }
        // boom points at a copy that's gone (this one was moved): point it here. Only our own link
        // to a missing app is changed; a link to another copy that exists is left for the user.
        if case .gone(let old) = boomLinkStatus {
            await installBoomCommand()
            if boomLinkStatus == .installed {
                boomLinkMessage = "Repaired: boom pointed at \(old), which is gone; it now points at this copy."
            }
            store.update { $0.boomPromptAnswered = true }
            return
        }
        guard !store.settings.boomPromptAnswered else { return }
        switch boomLinkStatus {
        case .installed, .foreign:
            // Already there (install.sh made it), or something else's: nothing to offer.
            store.update { $0.boomPromptAnswered = true }
            return
        case .missing, .otherCopy, .gone:
            break
        }
        try? await Task.sleep(nanoseconds: 800_000_000)
        let alert = NSAlert()
        alert.messageText = "Install the boom command?"
        alert.informativeText = "boom lets you and your agents speak from Terminal, for example: boom \"Done!\"\n\n"
            + "It is a link at \(boomLinkPath) to this app. You can install or remove it later in Settings ▸ General."
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Not Now")
        let install = await Self.show(alert) == .alertFirstButtonReturn
        store.update { $0.boomPromptAnswered = true }
        guard install else { return }
        await installBoomCommand()
        guard boomLinkStatus == .installed else {
            let failed = NSAlert()
            failed.messageText = "Couldn't install the boom command."
            failed.informativeText = boomLinkMessage ?? ""
            await Self.show(failed)
            return
        }
        if boomOnPath == false {
            let path = NSAlert()
            path.messageText = "One more step for boom"
            path.informativeText = "~/.local/bin isn't on your shell's PATH yet. Run this once in Terminal, "
                + "then open a new window:\n\n\(BoomLink.pathCommand)"
            path.addButton(withTitle: "Copy Command")
            path.addButton(withTitle: "Later")
            if await Self.show(path) == .alertFirstButtonReturn { copyPathCommand() }
        }
    }
}
