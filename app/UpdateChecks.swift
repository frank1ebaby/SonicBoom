// The app's side of updates (0.5.1): the daily check, what `boom` and the window are told, and the
// app menu's "Check for Updates…". The rules themselves are in Updates.swift.

import AppKit

extension BoomModel {
    enum UpdateCheckResult: Equatable {
        case upToDate, available(String), failed(String)
    }

    static let updateCommand = "boom --update"

    var updateCacheURL: URL { Updates.cacheURL(home: home) }

    /// SONIC_BOOM_NO_UPDATE_CHECK in the app's own environment or in ~/.zshrc.
    var updatesOffByEnvironment: Bool {
        Updates.isOffByEnvironment(ProcessInfo.processInfo.environment) || Updates.isOffByEnvironment(shellEnvironment)
    }

    var updatesEnabled: Bool { checkForUpdates && !updatesOffByEnvironment }

    /// The newer version the window's bar offers, until "Later" for it.
    var updateBarVersion: String? { updatesEnabled ? Updates.barVersion(updateCache, current: currentVersion) : nil }

    /// Checks about 10 s after launch, then looks every 6 hours whether a day has passed.
    func runUpdateChecks() async {
        await waitUntilReady()   // the ~/.zshrc environment (the off switch) is known by then
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        while !Task.isCancelled {
            if updatesEnabled, Updates.isDue(lastChecked: updateCache.lastChecked, now: Date()) {
                await checkForUpdatesNow()
            }
            try? await Task.sleep(nanoseconds: 6 * 3600 * 1_000_000_000)
        }
    }

    /// Asks GitHub now and records the answer. Failures are recorded as an attempt, nothing more.
    @discardableResult
    func checkForUpdatesNow() async -> UpdateCheckResult {
        isCheckingForUpdates = true
        defer { isCheckingForUpdates = false }
        let fetched = await Updates.fetchLatestTag(environment: ProcessInfo.processInfo.environment,
                                                   currentVersion: currentVersion)
        var cache = updateCache
        cache.lastChecked = Date()
        let result: UpdateCheckResult
        switch fetched {
        case .success(let tag):
            let latest = Updates.Version(tag)?.description ?? tag
            cache.latestVersion = latest
            result = Updates.isNewer(latest, than: currentVersion) ? .available(latest) : .upToDate
        case .failure(let error):
            result = .failed("\(error)")
        }
        setUpdateCache(cache)
        switch result {
        case .upToDate: updateCheckMessage = "Sonic Boom \(currentVersion) is up to date."
        case .available(let v): updateCheckMessage = "Sonic Boom \(v) is available. Run \(Self.updateCommand) in Terminal."
        case .failed(let why): updateCheckMessage = "Couldn't check: \(why)."
        }
        return result
    }

    /// Settings ▸ General's "Check Now": also brings back a bar that was put off with "Later".
    func checkNowFromSettings() async {
        if case .available(let v) = await checkForUpdatesNow(), updateCache.dismissed == v { undismiss() }
    }

    /// The app menu's "Check for Updates…": checks now and answers in an alert.
    func checkFromMenu() async {
        let result = await checkForUpdatesNow()
        let alert = NSAlert()
        switch result {
        case .upToDate:
            alert.messageText = "Sonic Boom \(currentVersion) is up to date."
        case .available(let v):
            if updateCache.dismissed == v { undismiss() }
            alert.messageText = "Sonic Boom \(v) is available."
            alert.informativeText = "You have \(currentVersion). To update, run this in Terminal:\n\n\(Self.updateCommand)"
            alert.addButton(withTitle: "Copy Command")
            alert.addButton(withTitle: "OK")
        case .failed(let why):
            alert.messageText = "Couldn't check for updates."
            alert.informativeText = why.prefix(1).uppercased() + why.dropFirst() + "."
        }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn, case .available = result { copyUpdateCommand() }
    }

    /// The bar's "Later": hide it until a newer version than this one.
    func dismissUpdateBar() {
        guard let v = updateBarVersion else { return }
        var cache = updateCache
        cache.dismissed = v
        setUpdateCache(cache)
    }

    func copyUpdateCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.updateCommand, forType: .string)
    }

    /// The newer version to put in a reply to `boom`: always for --status, otherwise once per version.
    func updateForReply(status: Bool) -> String? {
        guard updatesEnabled, let v = Updates.available(updateCache, current: currentVersion) else { return nil }
        let firstTime = Updates.pendingNotice(updateCache, current: currentVersion) != nil
        if firstTime {
            var cache = updateCache
            cache.cliNotified = v
            setUpdateCache(cache)
        }
        return status || firstTime ? v : nil
    }

    private func undismiss() {
        var cache = updateCache
        cache.dismissed = nil
        setUpdateCache(cache)
    }

    private func setUpdateCache(_ cache: Updates.Cache) {
        updateCache = cache
        Updates.saveCache(cache, to: updateCacheURL)
    }
}
