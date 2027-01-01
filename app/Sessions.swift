// Sessions (0.12.0): an ID for whoever calls `boom`, given with `--session` or BOOM_SESSION, and the
// list of sessions the user muted. Optional: without an ID nothing here is used.
//
// A muted session is an empty file, ~/.sonic-boom/muted/<ID>. `boom` makes and deletes it by itself,
// so muting works while the app is closed and survives a restart.

import Foundation

enum SessionID {
    static let rule = "1 to 64 letters, digits, - or _"

    /// The ID as used everywhere, in lowercase; nil if it isn't one. It becomes a file name, so
    /// nothing else is let through.
    static func cleaned(_ raw: String) -> String? {
        let allowed = raw.utf8.allSatisfy { c in
            (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c == 45 || c == 95
        }
        return allowed && (1...64).contains(raw.utf8.count) ? raw.lowercased() : nil
    }
}

struct MutedSessions: Sendable {
    let home: SonicBoomHome

    /// Shown to the caller, which is often an agent. How to unmute is up to the user, so it isn't said.
    static let message = "This session is muted by the user. Nothing was spoken."

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private func path(_ id: String) -> String { home.mutedURL.appendingPathComponent(id).path }

    func contains(_ id: String) -> Bool {
        var info = stat()
        return lstat(path(id), &info) == 0
    }

    /// The muted sessions; other files that end up in the folder don't count.
    var all: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: home.mutedURL.path)) ?? []).filter { SessionID.cleaned($0) != nil }
    }

    /// Doing it twice is fine.
    func mute(_ id: String) throws {
        if contains(id) { return }
        SonicBoomHome.ensurePrivateFolder(home.root)
        SonicBoomHome.ensurePrivateFolder(home.mutedURL)
        let fd = open(path(id), O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure(description: String(cString: strerror(errno))) }
        close(fd)
    }

    func unmute(_ id: String) throws {
        guard unlink(path(id)) != 0, errno != ENOENT, errno != ENOTDIR else { return }
        throw Failure(description: String(cString: strerror(errno)))
    }

    /// Tries all of them, then reports the first problem.
    func unmuteAll() throws {
        var problem: Error?
        for id in all {
            do { try unmute(id) } catch { problem = problem ?? error }
        }
        if let problem { throw problem }
    }
}

/// Says when the folder of muted sessions changes. macOS reports it, so nothing runs in between.
/// While the folder isn't there, the one above is watched until it is.
@MainActor
final class MutedSessionsWatcher {
    private let home: SonicBoomHome
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?

    init(home: SonicBoomHome, onChange: @escaping () -> Void) {
        self.home = home
        self.onChange = onChange
        watch()
    }

    private func watch() {
        source?.cancel()
        source = nil
        for folder in [home.mutedURL, home.root] {
            let fd = open(folder.path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename],
                                                                   queue: .main)
            let waiting = folder == home.root
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.changed(waiting: waiting) }
            }
            source.setCancelHandler { close(fd) }
            self.source = source
            source.resume()
            break
        }
        onChange()   // for whatever happened just before the watching began
    }

    private func changed(waiting: Bool) {
        let gone = source.map { !$0.data.isDisjoint(with: [.delete, .rename]) } ?? true
        if gone || (waiting && access(home.mutedURL.path, F_OK) == 0) { watch() } else if !waiting { onChange() }
    }
}
