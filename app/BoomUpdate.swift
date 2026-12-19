// `boom --update` (0.5.1): install the latest release by running that release's own install script.
//
//   1. this boom must be an installed copy (/Applications or ~/Applications)
//   2. ask GitHub for the latest release; stop if it isn't newer
//   3. fetch just that tag (depth 1) into an empty repo in a new temp folder, and check it out
//      (0.6.1: `git clone --branch` on an annotated tag printed a confusing warning)
//   4. check the clone's Info.plist matches the tag
//   5. run the clone's scripts/install.sh (with --user for an ~/Applications copy): it quits the app,
//      builds, swaps the app in place and relinks boom, leaving settings and saved keys alone
//   6. remove the temp folder
//
// The old copy only knows where the repository is and to run install.sh, so later versions can
// change how they build without breaking updates. No confirmation, like `brew upgrade`.
//
// 0.7.0: a release copy (the signed zip from GitHub Releases) updates from the release zip instead,
// with no build tools needed: see ReleaseUpdate.swift. This file keeps the source-copy path.

import AppKit
import Foundation

enum BoomUpdate {
    enum Location: Equatable { case system, user }

    /// Where this app is installed; nil if it isn't an installed copy (for example a build/ folder).
    static func location(of app: URL, environment env: [String: String]) -> Location? {
        guard app.lastPathComponent == "Sonic Boom.app" else { return nil }
        func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
        let parent = real(app.deletingLastPathComponent().path)
        var system = "/Applications"
        if env["SONIC_BOOM_INSTALL_TEST"] == "1", let custom = env["SONIC_BOOM_SYSTEM_APPS"], !custom.isEmpty { system = custom }
        let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        if parent == real(system) { return .system }
        if parent == real(home + "/Applications") { return .user }
        return nil
    }

    /// install.sh's arguments, so the update lands where this copy is.
    static func installArguments(_ location: Location) -> [String] { location == .user ? ["--user"] : [] }

    static func run(environment env: [String: String]) -> Int32 {
        guard let app = BoomCLI.appBundleURL(), let current = BoomCLI.appVersion() else {
            return fail("couldn't find the Sonic Boom app this boom belongs to")
        }
        if Distribution.kind(of: app) == .release { return runRelease(app: app, current: current, environment: env) }
        guard let location = location(of: app, environment: env) else {
            return fail("boom --update updates an installed Sonic Boom (in /Applications or ~/Applications); "
                        + "this one is at \(app.path). Install it with scripts/install.sh instead.")
        }

        say("Checking for the latest Sonic Boom release…")
        let tag: String
        switch fetchLatestTag(environment: env, currentVersion: current) {
        case .failure(let error): return fail("couldn't check for updates: \(error)")
        case .success(let found): tag = found
        }
        let latest = Updates.Version(tag)?.description ?? tag
        guard Updates.isNewer(latest, than: current) else {
            say("Sonic Boom \(current) is up to date.")
            return 0
        }
        guard run("/usr/bin/xcode-select", ["-p"], env: env, quiet: true) == 0 else {
            return fail("updating needs Apple's Command Line Tools (git and swiftc). Install them with: xcode-select --install")
        }

        say("Updating Sonic Boom \(current) → \(latest)…")
        guard let temp = makeTempFolder(env) else { return fail("couldn't make a temporary folder") }
        defer { removeTempFolder(temp) }
        let source = temp.appendingPathComponent("src")
        let repository = Updates.repositoryURL(environment: env)
        var gitEnv = env
        gitEnv["GIT_TERMINAL_PROMPT"] = "0"   // never stop to ask for a password
        let ref = "refs/tags/\(tag)"
        let fetched = run("/usr/bin/git", ["-c", "init.defaultBranch=main", "init", "--quiet", source.path],
                          env: gitEnv, quiet: false) == 0
            && run("/usr/bin/git", ["-C", source.path, "fetch", "--quiet", "--depth", "1", "--", repository, "\(ref):\(ref)"],
                   env: gitEnv, quiet: false) == 0
            && run("/usr/bin/git", ["-C", source.path, "-c", "advice.detachedHead=false", "checkout", "--quiet", "--detach", ref],
                   env: gitEnv, quiet: false) == 0
        guard fetched else { return fail("couldn't download \(tag) from \(repository). Nothing was changed.") }

        let plist = source.appendingPathComponent("app/Info.plist")
        let downloaded = (NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String) ?? "?"
        guard Updates.Version(downloaded) == Updates.Version(latest) else {
            return fail("the downloaded \(tag) says it is version \(downloaded). Nothing was changed.")
        }
        let installer = source.appendingPathComponent("scripts/install.sh")
        guard FileManager.default.fileExists(atPath: installer.path) else {
            return fail("the downloaded \(tag) has no scripts/install.sh. Nothing was changed.")
        }

        let installed = run("/bin/bash", [installer.path] + installArguments(location), env: env, quiet: false)
        guard installed == 0 else {
            return fail("the install script stopped (see its message above), so Sonic Boom wasn't updated.")
        }
        say("Updated to \(latest).")
        return 0
    }

    // MARK: A release copy (0.7.0)

    /// Downloads and checks the release zip (ReleaseUpdate), quits a running app just before the swap
    /// and opens the new one afterwards.
    static func runRelease(app: URL, current: String, environment env: [String: String]) -> Int32 {
        say("Checking for the latest Sonic Boom release…")
        // Tests run against a stand-in app; never quit or open the real one then.
        let manageApp = env["SONIC_BOOM_INSTALL_TEST"] != "1"
        var wasRunning = false
        let result = ReleaseUpdate.run(app: app, currentVersion: current, environment: env, say: say) {
            if manageApp { wasRunning = quitRunningApp() }
        }
        switch result {
        case .failure(let error):
            if wasRunning { reopen(app) }
            return fail("\(error). Nothing was changed.")
        case .success(.upToDate(let version)):
            say("Sonic Boom \(version) is up to date.")
            return 0
        case .success(.updated(let version)):
            if wasRunning { reopen(app) }
            say("Updated to \(version).")
            return 0
        }
    }

    /// Asks a running Sonic Boom to quit and waits for it (up to 10 s). True if one was running.
    static func quitRunningApp() -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.sonicBoomID)
            .filter { $0.processIdentifier != getpid() }
        guard !running.isEmpty else { return false }
        running.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, running.contains(where: { !$0.isTerminated }) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }

    static func reopen(_ app: URL) {
        run("/usr/bin/open", ["-g", app.path], env: ProcessInfo.processInfo.environment, quiet: true)
    }

    // MARK: Helpers

    /// The releases API, waited for (the CLI has no run loop to return to).
    static func fetchLatestTag(environment env: [String: String], currentVersion: String) -> Result<String, Updates.FetchError> {
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        let task = URLSession.shared.dataTask(with: Updates.request(environment: env, currentVersion: currentVersion)) { data, response, error in
            if let error {
                box.result = .failure(.network((error as NSError).localizedDescription))
            } else {
                box.result = Updates.tag(status: (response as? HTTPURLResponse)?.statusCode, data: data)
            }
            done.signal()
        }
        task.resume()
        done.wait()
        return box.result
    }

    private final class ResultBox: @unchecked Sendable {
        var result: Result<String, Updates.FetchError> = .failure(.unreadable)
    }

    /// A new private folder: $TMPDIR/sonic-boom-update.XXXXXX.
    static func makeTempFolder(_ env: [String: String]) -> URL? {
        let base = env["TMPDIR"].flatMap { $0.isEmpty ? nil : $0 } ?? NSTemporaryDirectory()
        var template = Array((URL(fileURLWithPath: base).appendingPathComponent("sonic-boom-update.XXXXXX").path).utf8CString)
        guard let made = mkdtemp(&template) else { return nil }
        return URL(fileURLWithPath: String(cString: made), isDirectory: true)
    }

    /// Removes only a folder made by makeTempFolder.
    static func removeTempFolder(_ url: URL) {
        guard url.lastPathComponent.hasPrefix("sonic-boom-update."), url.path.count > 20 else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Runs a program with an argument list (never through a shell); output goes to this terminal.
    @discardableResult
    static func run(_ program: String, _ arguments: [String], env: [String: String], quiet: Bool) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.environment = env
        if quiet {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }
        do { try process.run() } catch { return 127 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Prints a line and flushes it, so it lands in order with git's and install.sh's output.
    static func say(_ line: String) {
        print(line)
        fflush(stdout)
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("boom: \(message)\n".utf8))
        return BoomCLI.Exit.error.rawValue
    }
}
