// How this copy of Sonic Boom was installed, and the `boom` command link (0.7.0).
//
// Two kinds of copies get updates in different ways:
//   - release: the zip from GitHub Releases, built and signed by scripts/package.sh, which adds
//     SonicBoomDistribution = release to Info.plist. It updates itself ("Update Now").
//   - source:  built on the user's Mac (scripts/build.sh, install.sh). It updates with
//     `boom --update`, which builds the new release from source.
//
// The `boom` command is a link ~/.local/bin/boom → <app>/Contents/MacOS/SonicBoom. The app installs,
// repairs and removes it with the same rule install.sh follows: only a missing link, or a link into a
// Sonic Boom.app, is ever replaced or removed.

import Foundation

enum Distribution {
    static let infoKey = "SonicBoomDistribution"

    enum Kind: String, Equatable { case release, source }

    /// The kind of the app at `app` (a copy without the key is self-built).
    static func kind(of app: URL) -> Kind {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return (info?[infoKey] as? String) == Kind.release.rawValue ? .release : .source
    }

    /// True when macOS is running the app from somewhere temporary: straight out of a downloaded zip
    /// (App Translocation runs it from a hidden, random path), or from a mounted disk image. A `boom`
    /// link to such a path breaks, and updating it in place is meaningless.
    static func isTemporaryLocation(_ app: URL) -> Bool {
        let path = app.standardizedFileURL.path
        return path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/")
    }

    static let moveToApplicationsMessage =
        "Move Sonic Boom to your Applications folder, then open it again from there."
}

enum BoomLink {
    enum Status: Equatable {
        /// The link points at this app.
        case installed
        /// Nothing at ~/.local/bin/boom.
        case missing
        /// Our link, but to another Sonic Boom copy (an older install, or a second one).
        case otherCopy(String)
        /// Our link, to a copy that isn't there any more (the app was moved, 0.9.1 R2-14).
        case gone(String)
        /// Something that isn't Sonic Boom's: never touched.
        case foreign
    }

    enum LinkError: Error, CustomStringConvertible, Equatable {
        case notOurs, temporaryLocation, failed(String)
        var description: String {
            switch self {
            case .notOurs: return "~/.local/bin/boom belongs to something else, so it was left alone. Rename or remove it, then try again."
            case .temporaryLocation: return Distribution.moveToApplicationsMessage
            case .failed(let why): return why
            }
        }
    }

    static let executableSuffix = "/Sonic Boom.app/Contents/MacOS/SonicBoom"

    static func folder(home: String) -> String { home + "/.local/bin" }
    static func path(home: String) -> String { folder(home: home) + "/boom" }
    static func target(app: URL) -> String { app.standardizedFileURL.path + "/Contents/MacOS/SonicBoom" }

    static func status(app: URL, home: String) -> Status {
        let link = path(home: home)
        var info = stat()
        guard lstat(link, &info) == 0 else { return .missing }
        guard (info.st_mode & S_IFMT) == S_IFLNK,
              let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { return .foreign }
        guard destination.hasSuffix(executableSuffix) else { return .foreign }
        if destination == target(app: app) { return .installed }
        // Same app reached through another spelling of the path (e.g. /private/var vs /var).
        let resolved = URL(fileURLWithPath: destination).resolvingSymlinksInPath().path
        let ours = URL(fileURLWithPath: target(app: app)).resolvingSymlinksInPath().path
        if resolved == ours { return .installed }
        return FileManager.default.fileExists(atPath: destination) ? .otherCopy(destination) : .gone(destination)
    }

    /// Creates or repairs the link. Never replaces something that isn't Sonic Boom's.
    static func install(app: URL, home: String) -> Result<Void, LinkError> {
        if Distribution.isTemporaryLocation(app) { return .failure(.temporaryLocation) }
        switch status(app: app, home: home) {
        case .installed: return .success(())
        case .foreign: return .failure(.notOurs)
        case .missing, .otherCopy, .gone: break
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: folder(home: home), withIntermediateDirectories: true)
            // A new link beside the old one, then rename over it: the command is never missing halfway.
            let temp = folder(home: home) + "/.boom.\(getpid()).tmp"
            try? fm.removeItem(atPath: temp)
            try fm.createSymbolicLink(atPath: temp, withDestinationPath: target(app: app))
            guard rename(temp, path(home: home)) == 0 else {
                try? fm.removeItem(atPath: temp)
                return .failure(.failed("couldn't create ~/.local/bin/boom (\(String(cString: strerror(errno))))"))
            }
            return .success(())
        } catch {
            return .failure(.failed("couldn't create ~/.local/bin/boom (\(error.localizedDescription))"))
        }
    }

    /// Removes the link, only if it is Sonic Boom's.
    static func remove(app: URL, home: String) -> Result<Void, LinkError> {
        switch status(app: app, home: home) {
        case .missing: return .success(())
        case .foreign: return .failure(.notOurs)
        case .installed, .otherCopy, .gone:
            guard unlink(path(home: home)) == 0 else {
                return .failure(.failed("couldn't remove ~/.local/bin/boom (\(String(cString: strerror(errno))))"))
            }
            return .success(())
        }
    }

    /// True if `pathVariable` (a PATH value) includes ~/.local/bin.
    static func isOnPath(_ pathVariable: String?, home: String) -> Bool {
        guard let pathVariable else { return false }
        let wanted = folder(home: home)
        return pathVariable.split(separator: ":").contains { entry in
            let e = String(entry).replacingOccurrences(of: "$HOME", with: home)
            return e == wanted || e == wanted + "/" || e == "~/.local/bin"
        }
    }

    /// The line that puts ~/.local/bin on the PATH for zsh, as a command to paste into Terminal.
    static let pathCommand = #"echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc"#
}
