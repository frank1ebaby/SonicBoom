// Updating a release copy (0.7.0): download the release zip from GitHub, check it, swap the app in
// place. Used by the app's "Update Now" and by `boom --update` on a release copy. Self-built copies
// update from source instead (BoomUpdate.swift).
//
//   1. ask the releases API for the latest release; stop if it isn't newer
//   2. find its Sonic-Boom-<version>.zip; download it (size cap) into a private staging folder made
//      next to the app, so the final swap is a rename on one disk
//   3. check the zip's SHA-256 against GitHub's digest for it (or the release's SHA256SUMS)
//   4. unpack with ditto; there must be exactly one Sonic Boom.app
//   5. check it: Sonic Boom's bundle ID, the release's version, marked as a release copy, a valid
//      signature that meets the running copy's own designated requirement, i.e. signed with the
//      same certificate. So only a release signed with the maintainer's key can replace it.
//   6. rename the current app aside, move the new one in (putting the old one back on failure),
//      and remove the staging folder
//
// Nothing is changed unless every check passes. Blocking: call it off the main thread.

import CryptoKit
import Foundation
import Security

enum ReleaseUpdate {
    static let maxDownloadBytes = 50 * 1024 * 1024
    static let downloadPrefix = "https://github.com/frank1ebaby/SonicBoom/releases/download/"
    static let checksumsName = "SHA256SUMS"
    static let stagingPrefix = ".sonic-boom-update."

    static func assetName(_ version: String) -> String { "Sonic-Boom-\(version).zip" }

    // MARK: The release

    struct Asset: Equatable, Sendable {
        var name: String
        var url: URL
        var size: Int
        /// Hex SHA-256 from GitHub's "digest" ("sha256:…"), when it lists one.
        var sha256: String?
    }

    struct Release: Equatable, Sendable {
        var tag: String
        var version: String
        var assets: [Asset]
    }

    static func release(from data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, let version = Updates.Version(tag) else { return nil }
        let assets = (json["assets"] as? [[String: Any]] ?? []).compactMap { item -> Asset? in
            guard let name = item["name"] as? String,
                  let link = item["browser_download_url"] as? String, let url = URL(string: link) else { return nil }
            var sha: String?
            if let digest = item["digest"] as? String, digest.hasPrefix("sha256:") {
                sha = String(digest.dropFirst("sha256:".count)).lowercased()
            }
            return Asset(name: name, url: url, size: item["size"] as? Int ?? 0, sha256: sha)
        }
        return Release(tag: tag, version: version.description, assets: assets)
    }

    /// Only our repository's release downloads, over HTTPS; file:// too in test mode.
    static func isAllowedDownload(_ url: URL, environment env: [String: String]) -> Bool {
        if url.absoluteString.hasPrefix(downloadPrefix) { return true }
        return Updates.isTesting(env) && url.isFileURL
    }

    /// The checksum for `name` in a SHA256SUMS file ("<hex>  <name>" lines).
    static func checksum(for name: String, in sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let file = parts[1].hasPrefix("*") ? parts[1].dropFirst() : parts[1]
            let hex = parts[0].lowercased()
            if file == name, hex.count == 64, hex.allSatisfy(\.isHexDigit) { return hex }
        }
        return nil
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Errors and results

    enum UpdateError: Error, CustomStringConvertible, Equatable {
        case notRelease, temporaryLocation, notWritable(String), check(Updates.FetchError), noAsset(String),
             badURL, tooLarge, download(String), noChecksum, checksumMismatch, unpack, notSonicBoom,
             wrongVersion(String), notMarked, signature(String), swap(String)

        var description: String {
            switch self {
            case .notRelease: return "this copy was built from source; update it with boom --update in Terminal"
            case .temporaryLocation: return Distribution.moveToApplicationsMessage
            case .notWritable(let folder): return "your account can't change \(folder). Ask an administrator to update Sonic Boom, or install it in ~/Applications"
            case .check(let error): return "couldn't check for updates: \(error)"
            case .noAsset(let name): return "the release has no \(name)"
            case .badURL: return "the release's download isn't from Sonic Boom's GitHub releases"
            case .tooLarge: return "the download is larger than expected"
            case .download(let why): return "couldn't download the update (\(why))"
            case .noChecksum: return "the release lists no checksum for its zip"
            case .checksumMismatch: return "the download doesn't match the release's checksum"
            case .unpack: return "couldn't unpack the update"
            case .notSonicBoom: return "the download doesn't contain Sonic Boom"
            case .wrongVersion(let v): return "the downloaded app says it is version \(v)"
            case .notMarked: return "the downloaded app isn't a release build"
            case .signature(let why): return "the downloaded app's signature isn't Sonic Boom's (\(why))"
            case .swap(let why): return "couldn't replace the app (\(why)); the current version is still in place"
            }
        }
    }

    enum Outcome: Equatable { case upToDate(String), updated(String) }

    // MARK: The update

    /// `beforeSwap` runs once every check has passed, just before the app is replaced (boom uses it
    /// to quit a running app).
    static func run(app: URL, currentVersion: String, environment env: [String: String],
                    say: (String) -> Void = { _ in }, beforeSwap: () -> Void = {}) -> Result<Outcome, UpdateError> {
        guard Distribution.kind(of: app) == .release else { return .failure(.notRelease) }
        guard !Distribution.isTemporaryLocation(app) else { return .failure(.temporaryLocation) }
        let parent = app.deletingLastPathComponent()
        guard access(parent.path, W_OK) == 0 else { return .failure(.notWritable(parent.path)) }

        // 1. The latest release.
        let request = Updates.request(environment: env, currentVersion: currentVersion)
        let answer = fetch(request, limit: 1 << 20)
        let release: Release
        switch answer {
        case .failure(let why): return .failure(.check(.network(why.message)))
        case .success(let (status, data)):
            if case .failure(let error) = Updates.tag(status: status, data: data) { return .failure(.check(error)) }
            guard let found = Self.release(from: data) else { return .failure(.check(.unreadable)) }
            release = found
        }
        guard Updates.isNewer(release.version, than: currentVersion) else { return .success(.upToDate(currentVersion)) }

        // 2. Its zip, and the checksum to hold it to.
        let name = assetName(release.version)
        guard let asset = release.assets.first(where: { $0.name == name }) else { return .failure(.noAsset(name)) }
        guard isAllowedDownload(asset.url, environment: env) else { return .failure(.badURL) }
        guard asset.size <= maxDownloadBytes else { return .failure(.tooLarge) }
        var expected = asset.sha256
        if expected == nil, let sums = release.assets.first(where: { $0.name == checksumsName }),
           isAllowedDownload(sums.url, environment: env),
           case .success(let (_, data)) = fetch(URLRequest(url: sums.url, timeoutInterval: 30), limit: 64 * 1024) {
            expected = checksum(for: name, in: String(decoding: data, as: UTF8.self))
        }
        guard let expected else { return .failure(.noChecksum) }

        say("Downloading Sonic Boom \(release.version)…")
        let zip: Data
        switch fetch(URLRequest(url: asset.url, timeoutInterval: 120), limit: maxDownloadBytes) {
        case .failure(let why): return .failure(.download(why.message))
        case .success(let (status, data)):
            if let status, status != 200 { return .failure(.download("HTTP \(status)")) }
            zip = data
        }
        guard sha256(zip) == expected else { return .failure(.checksumMismatch) }

        // 3. Unpack and check, in a staging folder beside the app.
        guard let staging = makeStaging(in: parent) else { return .failure(.swap("couldn't make a staging folder")) }
        defer { removeStaging(staging) }
        let zipFile = staging.appendingPathComponent(name)
        let unpacked = staging.appendingPathComponent("new", isDirectory: true)
        guard (try? zip.write(to: zipFile)) != nil,
              BoomUpdate.run("/usr/bin/ditto", ["-x", "-k", zipFile.path, unpacked.path], env: env, quiet: true) == 0
        else { return .failure(.unpack) }
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: unpacked.path)) ?? []
        guard contents == ["Sonic Boom.app"] else { return .failure(.notSonicBoom) }
        let newApp = unpacked.appendingPathComponent("Sonic Boom.app")
        let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
        guard (info?["CFBundleIdentifier"] as? String) == Bundle.sonicBoomID else { return .failure(.notSonicBoom) }
        let newVersion = info?["CFBundleShortVersionString"] as? String ?? "?"
        guard Updates.Version(newVersion) == Updates.Version(release.version) else { return .failure(.wrongVersion(newVersion)) }
        guard Distribution.kind(of: newApp) == .release else { return .failure(.notMarked) }
        if let problem = signatureProblem(new: newApp, current: app) { return .failure(.signature(problem)) }

        // 4. Swap: the old app aside, the new one in; the old one back if that fails.
        say("Installing Sonic Boom \(release.version)…")
        beforeSwap()
        let aside = staging.appendingPathComponent("old.app")
        guard rename(app.path, aside.path) == 0 else { return .failure(.swap(String(cString: strerror(errno)))) }
        guard rename(newApp.path, app.path) == 0 else {
            let why = String(cString: strerror(errno))
            _ = rename(aside.path, app.path)
            return .failure(.swap(why))
        }
        return .success(.updated(release.version))
    }

    /// Nil if `new` has a valid signature that meets `current`'s designated requirement (and that
    /// requirement names a certificate, so an ad-hoc copy can never accept anything); else why not.
    static func signatureProblem(new: URL, current: URL) -> String? {
        var currentCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(current as CFURL, [], &currentCode) == errSecSuccess, let currentCode else {
            return "couldn't read this copy's signature"
        }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(currentCode, [], &requirement) == errSecSuccess, let requirement else {
            return "this copy has no designated requirement"
        }
        var text: CFString?
        SecRequirementCopyString(requirement, [], &text)
        guard let text, (text as String).contains("certificate") else { return "this copy isn't certificate-signed" }
        var newCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(new as CFURL, [], &newCode) == errSecSuccess, let newCode else {
            return "couldn't read its signature"
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(newCode, flags, requirement)
        return status == errSecSuccess ? nil : "error \(status)"
    }

    // MARK: Helpers

    struct FetchFailure: Error { let message: String }

    /// A blocking GET (or file:// read in tests), refusing bodies over `limit` bytes.
    static func fetch(_ request: URLRequest, limit: Int) -> Result<(Int?, Data), FetchFailure> {
        let done = DispatchSemaphore(value: 0)
        let box = FetchBox()
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                box.result = .failure(FetchFailure(message: (error as NSError).localizedDescription))
            } else if let data, data.count <= limit {
                box.result = .success(((response as? HTTPURLResponse)?.statusCode, data))
            } else {
                box.result = .failure(FetchFailure(message: data == nil ? "no data" : "too large"))
            }
            done.signal()
        }
        task.resume()
        done.wait()
        return box.result
    }

    private final class FetchBox: @unchecked Sendable {
        var result: Result<(Int?, Data), FetchFailure> = .failure(FetchFailure(message: "no answer"))
    }

    /// A new private folder beside the app: <parent>/.sonic-boom-update.XXXXXX.
    static func makeStaging(in parent: URL) -> URL? {
        var template = Array(parent.appendingPathComponent(stagingPrefix + "XXXXXX").path.utf8CString)
        guard let made = mkdtemp(&template) else { return nil }
        return URL(fileURLWithPath: String(cString: made), isDirectory: true)
    }

    /// Removes only a folder made by makeStaging.
    static func removeStaging(_ url: URL) {
        guard url.lastPathComponent.hasPrefix(stagingPrefix), url.lastPathComponent.count > stagingPrefix.count else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

extension Bundle {
    static let sonicBoomID = "io.github.frank1ebaby.sonic-boom"
}

