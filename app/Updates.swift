// Updates (0.5.1): find the latest published release on GitHub, remember what the person was told,
// and decide when to check again. Shared by the app (the daily check, the window bar) and by
// `boom --update` (which installs the release; see BoomUpdate.swift).
//
//   ~/.sonic-boom/update.json  0600  lastChecked, latestVersion, cliNotified, dismissed
//
// Only the app writes the cache. Nothing here ever runs on its own beyond a GET of one JSON file.

import Foundation

enum Updates {
    static let repository = "https://github.com/frank1ebaby/SonicBoom.git"
    static let latestRelease = "https://api.github.com/repos/frank1ebaby/SonicBoom/releases/latest"
    /// How long the app waits between checks (a failed attempt counts too).
    static let checkInterval: TimeInterval = 24 * 3600
    /// Set to 1 (or true/yes) to turn the daily check off, in the environment or ~/.zshrc.
    static let offVariable = "SONIC_BOOM_NO_UPDATE_CHECK"
    /// Test hooks (SONIC_BOOM_RELEASES_URL, SONIC_BOOM_REPO_URL) are honoured only with this set to 1,
    /// so a normal install can never be pointed somewhere else to fetch code.
    static let testVariable = "SONIC_BOOM_UPDATE_TEST"

    // MARK: Where to look

    static func isTesting(_ env: [String: String]) -> Bool { env[testVariable] == "1" }

    static func releasesURL(environment env: [String: String]) -> URL {
        if isTesting(env), let custom = env["SONIC_BOOM_RELEASES_URL"], let url = URL(string: custom) { return url }
        return URL(string: latestRelease)!
    }

    static func repositoryURL(environment env: [String: String]) -> String {
        if isTesting(env), let custom = env["SONIC_BOOM_REPO_URL"], !custom.isEmpty { return custom }
        return repository
    }

    // MARK: Versions

    /// A plain release version: "v0.5.2" or "0.5.2", numbers only (no "-beta"), 1 to 4 parts.
    struct Version: Comparable, CustomStringConvertible, Sendable {
        let parts: [Int]

        init?(_ text: String) {
            var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
            let pieces = s.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...4).contains(pieces.count) else { return nil }
            var parts: [Int] = []
            for piece in pieces {
                guard !piece.isEmpty, piece.allSatisfy(\.isASCII), piece.allSatisfy(\.isNumber),
                      let n = Int(piece) else { return nil }
                parts.append(n)
            }
            self.parts = parts
        }

        static func < (a: Version, b: Version) -> Bool {
            for i in 0..<max(a.parts.count, b.parts.count) {
                let x = i < a.parts.count ? a.parts[i] : 0, y = i < b.parts.count ? b.parts[i] : 0
                if x != y { return x < y }
            }
            return false
        }

        static func == (a: Version, b: Version) -> Bool { !(a < b) && !(b < a) }

        var description: String { parts.map(String.init).joined(separator: ".") }
    }

    /// True if `latest` is a plain release version newer than `current`.
    static func isNewer(_ latest: String?, than current: String) -> Bool {
        guard let latest, let l = Version(latest), let c = Version(current) else { return false }
        return l > c
    }

    // MARK: The releases API

    enum FetchError: Error, CustomStringConvertible, Equatable {
        case noRelease, unreadable, http(Int), network(String)
        var description: String {
            switch self {
            case .noRelease: return "no release has been published yet"
            case .unreadable: return "couldn't read GitHub's answer"
            case .http(let code): return "GitHub answered with HTTP \(code)"
            case .network(let message): return "couldn't reach GitHub (\(message))"
            }
        }
    }

    /// The release's tag ("v0.5.2") from the releases API's JSON. Nil if it isn't a plain version.
    static func latestTag(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, Version(tag) != nil else { return nil }
        return tag
    }

    static func request(environment env: [String: String], currentVersion: String) -> URLRequest {
        var request = URLRequest(url: releasesURL(environment: env), timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SonicBoom/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Checks one answer: an HTTP status (nil for file:// in tests) and the body.
    static func tag(status: Int?, data: Data?) -> Result<String, FetchError> {
        if let status, status == 404 { return .failure(.noRelease) }
        if let status, status != 200 { return .failure(.http(status)) }
        guard let data, let tag = latestTag(from: data) else { return .failure(.unreadable) }
        return .success(tag)
    }

    /// Asks GitHub for the latest release's tag.
    static func fetchLatestTag(environment env: [String: String], currentVersion: String) async -> Result<String, FetchError> {
        do {
            let (data, response) = try await URLSession.shared.data(for: request(environment: env, currentVersion: currentVersion))
            return tag(status: (response as? HTTPURLResponse)?.statusCode, data: data)
        } catch {
            return .failure(.network((error as NSError).localizedDescription))
        }
    }

    // MARK: The cache

    struct Cache: Codable, Equatable, Sendable {
        var lastChecked: Date?
        /// The latest release found ("0.5.2"), whether or not it's newer than this copy.
        var latestVersion: String?
        /// The version `boom` has already announced on stderr.
        var cliNotified: String?
        /// The version the window's bar was dismissed for ("Later").
        var dismissed: String?
    }

    static func cacheURL(home: SonicBoomHome) -> URL { home.root.appendingPathComponent("update.json") }

    /// A missing or broken file reads as an empty cache.
    static func loadCache(_ url: URL) -> Cache {
        guard let data = try? Data(contentsOf: url) else { return Cache() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Cache.self, from: data)) ?? Cache()
    }

    /// Atomic and private (0600), like settings.json.
    static func saveCache(_ cache: Cache, to url: URL) {
        SonicBoomHome.ensurePrivateFolder(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(cache) else { return }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".update.json.tmp")
        FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600])
        if rename(temp.path, url.path) != 0 { try? FileManager.default.removeItem(at: temp) }
    }

    // MARK: Rules

    /// Off if the setting is off, or the environment says so.
    static func isEnabled(setting: Bool, environment env: [String: String]) -> Bool {
        let off = env[offVariable]?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return setting && !["1", "true", "yes"].contains(off)
    }

    static func isOffByEnvironment(_ env: [String: String]) -> Bool { !isEnabled(setting: true, environment: env) }

    /// Time for the daily check? A clock that went backwards counts as due.
    static func isDue(lastChecked: Date?, now: Date) -> Bool {
        guard let lastChecked else { return true }
        let elapsed = now.timeIntervalSince(lastChecked)
        return elapsed >= checkInterval || elapsed < 0
    }

    /// The newer version available, if any.
    static func available(_ cache: Cache, current: String) -> String? {
        isNewer(cache.latestVersion, than: current) ? cache.latestVersion : nil
    }

    /// The version `boom` should announce now (once per version).
    static func pendingNotice(_ cache: Cache, current: String) -> String? {
        guard let v = available(cache, current: current), cache.cliNotified != v else { return nil }
        return v
    }

    /// The version the window's bar should show (until "Later" for that version).
    static func barVersion(_ cache: Cache, current: String) -> String? {
        guard let v = available(cache, current: current), cache.dismissed != v else { return nil }
        return v
    }

    static func notice(_ latest: String, current: String) -> String {
        "Sonic Boom \(latest) is available (you have \(current)). Run: boom --update"
    }
}
