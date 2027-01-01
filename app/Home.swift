// ~/.sonic-boom: the one folder that holds everything Sonic Boom writes.
//
//   ~/.sonic-boom/            0700
//   ├── settings.json         0600  engine, voice ids, mute, window frame
//   ├── logs/speech.log       0600  timings only (rotated at 1 MB to speech.log.1)
//   ├── muted/<session ID>    0600  one empty file per muted session (folder 0700)
//   ├── update.json           0600  update check: last checked, latest version, what was shown
//   └── boom.sock             0600  CLI ↔ app socket
//
// SONIC_BOOM_HOME overrides the location (tests).

import Foundation

struct SonicBoomHome: Sendable {
    let root: URL

    static let folderName = ".sonic-boom"

    init(root: URL) { self.root = root }

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let custom = environment["SONIC_BOOM_HOME"], !custom.isEmpty {
            root = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            root = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(Self.folderName, isDirectory: true)
        }
    }

    var settingsURL: URL { root.appendingPathComponent("settings.json") }
    var logsURL: URL { root.appendingPathComponent("logs", isDirectory: true) }
    var speechLogURL: URL { logsURL.appendingPathComponent("speech.log") }
    var mutedURL: URL { root.appendingPathComponent("muted", isDirectory: true) }
    var socketPath: String { root.appendingPathComponent("boom.sock").path }

    /// Creates `url` (and parents) if needed and makes it private to the user.
    static func ensurePrivateFolder(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        chmod(url.path, 0o700)
    }
}
