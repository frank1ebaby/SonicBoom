// The app's side of updates (0.5.1): the daily check, what `boom` and the window are told, and the
// app menu's "Check for Updates…". The rules themselves are in Updates.swift.
// 0.7.0: a release copy updates itself ("Update Now", ReleaseUpdate.swift); a self-built copy is
// told to run boom --update.

import AppKit

extension BoomModel {
    enum UpdateCheckResult: Equatable {
        case upToDate, available(String), failed(String)
    }

    static let updateCommand = "boom --update"

    /// A release copy updates from inside the app; a self-built one with boom --update.
    var updatesInApp: Bool { copyKind == .release }

    /// How to get a newer version, for messages.
    var howToUpdate: String {
        updatesInApp ? "Click Update Now in Settings ▸ Updates." : "Run \(Self.updateCommand) in Terminal."
    }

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
        case .available(let v): updateCheckMessage = "Sonic Boom \(v) is available. \(howToUpdate)"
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
            if updatesInApp {
                alert.informativeText = "You have \(currentVersion). Sonic Boom will download the new version, "
                    + "check its signature, and restart."
                alert.addButton(withTitle: "Update Now")
                alert.addButton(withTitle: "Not Now")
            } else {
                alert.informativeText = "You have \(currentVersion). To update, run this in Terminal:\n\n\(Self.updateCommand)"
                alert.addButton(withTitle: "Copy Command")
                alert.addButton(withTitle: "OK")
            }
            alert.addButton(withTitle: "What's New")   // 0.8.0: opens Settings ▸ Updates
        case .failed(let why):
            alert.messageText = "Couldn't check for updates."
            alert.informativeText = why.prefix(1).uppercased() + why.dropFirst() + "."
        }
        let answer = await Self.show(alert)
        guard case .available = result else { return }
        if answer == .alertThirdButtonReturn {
            openSettings(.updates)
            await loadReleaseNotes(force: true)
            return
        }
        guard answer == .alertFirstButtonReturn else { return }
        if updatesInApp { await updateNow() } else { copyUpdateCommand() }
    }

    /// Fetches the latest releases' notes for Settings ▸ Updates; once per launch unless `force`.
    func loadReleaseNotes(force: Bool = false) async {
        guard !releaseNotesLoading, force || releaseNotes.isEmpty else { return }
        releaseNotesLoading = true
        defer { releaseNotesLoading = false }
        switch await ReleaseNotes.fetch(environment: ProcessInfo.processInfo.environment, currentVersion: currentVersion) {
        case .success(let releases):
            releaseNotes = releases
            releaseNotesError = releases.isEmpty ? "No releases yet." : nil
            // Notes for a release newer than the last check found: check again, so the update
            // status above them agrees (0.9.1, R2-10).
            if let newest = releases.first?.version, updatesEnabled, !isCheckingForUpdates,
               Updates.isNewer(newest, than: updateCache.latestVersion ?? currentVersion) {
                await checkForUpdatesNow()
            }
        case .failure:
            releaseNotesError = "Couldn't load the release notes. Check your connection, then Refresh."
        }
    }

    /// "Update Now" (release copies): download, check and swap in the new version, then restart.
    /// On failure nothing is changed and the reason shows in updateProgress.
    func updateNow() async {
        guard updatesInApp, !isUpdating else { return }
        isUpdating = true
        updateProgress = "Checking for the latest release…"
        let app = appURL, current = currentVersion, env = ProcessInfo.processInfo.environment
        let result = await Task.detached {
            ReleaseUpdate.run(app: app, currentVersion: current, environment: env, say: { line in
                Task { @MainActor in BoomModel.shared.updateProgress = line }
            })
        }.value
        isUpdating = false
        switch result {
        case .success(.upToDate(let v)):
            updateProgress = "Sonic Boom \(v) is up to date."
        case .success(.updated(let v)):
            updateProgress = "Updated to \(v). Restarting…"
            relaunch()
        case .failure(let error):
            let why = "\(error)"
            updateProgress = "Couldn't update: \(why). Nothing was changed."
            let alert = NSAlert()
            alert.messageText = "Couldn't update Sonic Boom."
            alert.informativeText = why.prefix(1).uppercased() + why.dropFirst() + ". Nothing was changed."
            await Self.show(alert)
        }
    }

    /// Shows an alert and waits for its answer while the app keeps answering `boom` (0.9.1, R2-13).
    @discardableResult
    static func show(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        await AlertWindow(alert).answer()
    }

    /// Quits, and opens the (new) app at the same path once this process is gone.
    private func relaunch() {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                            "sh", String(getpid()), appURL.path]
        waiter.standardOutput = FileHandle.nullDevice
        waiter.standardError = FileHandle.nullDevice
        do { try waiter.run() } catch {
            updateProgress = "Updated. Quit and reopen Sonic Boom to finish."
            return
        }
        NSApp.terminate(nil)
    }

    /// The bar's "Skip This Version": hide it until a newer version than this one.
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
    /// --status shows it on stdout without using up the one-time stderr notice (0.9.1, R2-08).
    func updateForReply(status: Bool) -> String? {
        guard updatesEnabled, let v = Updates.available(updateCache, current: currentVersion) else { return nil }
        if status { return v }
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
