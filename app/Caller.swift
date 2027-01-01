// Who is running `boom`, so agents can speak together (0.10.0): a new message cuts off only the same
// speaker's older one. No setup needed; `--from` names a speaker by hand.

import Foundation

struct Caller: Equatable {
    /// The speaker typing in the window (and Test in Settings). Computer-use agents all type in the
    /// same box, so they share it.
    static let window = "window"
    /// Used when nothing about the caller can be found out.
    static let unknown = Caller(key: "boom", name: nil)

    /// Same key, same speaker. Goes to the app only; never logged.
    let key: String
    /// Shown beside the message in Recent, when known.
    let name: String?

    /// The session ID this caller was given (`--session`, BOOM_SESSION), if any (0.12.0).
    var session: String? { Self.session(key: key) }

    static func session(key: String) -> String? {
        key.hasPrefix(sessionPrefix) ? String(key.dropFirst(sessionPrefix.count)) : nil
    }
    private static let sessionPrefix = "session:"
    static func key(session: String) -> String { sessionPrefix + session }
    static func key(name: String) -> String { "from:\(name.lowercased())" }

    /// One process above `boom`.
    struct Process: Equatable {
        let pid: Int32
        let name: String
        /// Its terminal, if it has one.
        let terminal: Int32?
    }

    static func find(from: String?, session: String? = nil, environment env: [String: String]) -> Caller {
        find(from: from, session: session, environment: env, ancestors: ancestors(),
             folder: FileManager.default.currentDirectoryPath, arguments: arguments)
    }

    /// A session ID alone decides who the speaker is; the name is still found out, to show it: the ID
    /// never is (0.12.0). Without one, in order: the name given with `--from`; the agent's own session ID; the terminal tab; the
    /// program that called, with its folder (one app can run several agents).
    static func find(from: String?, session: String? = nil, environment env: [String: String], ancestors: [Process],
                     folder: String, arguments: (Int32) -> [String]) -> Caller {
        if let session {
            let name = find(from: from, environment: env, ancestors: ancestors, folder: folder, arguments: arguments).name
            return Caller(key: key(session: session), name: name)
        }
        if let name = from.flatMap(VoiceNames.cleaned) {
            return Caller(key: key(name: name), name: name)
        }
        func value(_ name: String) -> String? { env[name].flatMap { $0.isEmpty ? nil : $0 } }
        // One agent can start another, which then inherits its variables: use every ID there is.
        let claude = value("CLAUDE_CODE_SESSION_ID")
        let codex = value("CODEX_THREAD_ID") ?? codexNotifyThread(ancestors, arguments)
        let nearest = ancestors.lazy.compactMap { agentNames[$0.name.lowercased()] }.first
        if claude != nil || codex != nil {
            let ids = [claude.map { "claude:\($0)" }, codex.map { "codex:\($0)" }].compactMap { $0 }
            let name = codex == nil ? "Claude Code" : claude == nil ? "Codex" : nearest ?? "Codex"
            return Caller(key: ids.joined(separator: "+"), name: name)
        }
        // Agents often run commands without a terminal, but were started in one.
        if let terminal = ancestors.lazy.compactMap(\.terminal).first {
            return Caller(key: "terminal:\(terminal)", name: nearest)
        }
        // Skip what a hook is made of: it's a new process each time.
        if let program = ancestors.first(where: { !isHelper($0.name) }) {
            return Caller(key: "program:\(program.pid):\(folder)", name: nearest)
        }
        return unknown
    }

    private static let agentNames = ["claude": "Claude Code", "codex": "Codex"]

    private static func isHelper(_ name: String) -> Bool {
        let name = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return ["sh", "bash", "zsh", "dash", "fish", "env", "node", "ruby", "perl", "osascript", "timeout"].contains(name)
            || name.hasPrefix("python")
    }

    /// Codex's `notify` command gets no CODEX_THREAD_ID; the thread is in the JSON Codex passes it,
    /// which is an argument of the script running `boom`. Only the ID is taken from it.
    private static func codexNotifyThread(_ ancestors: [Process], _ arguments: (Int32) -> [String]) -> String? {
        struct Payload: Decodable {
            let thread: String
            enum CodingKeys: String, CodingKey { case thread = "thread-id" }
        }
        for process in ancestors.prefix(4) {
            for argument in arguments(process.pid) where argument.hasPrefix("{") && argument.contains("\"thread-id\"") {
                if let payload = try? JSONDecoder().decode(Payload.self, from: Data(argument.utf8)), !payload.thread.isEmpty {
                    return payload.thread
                }
            }
        }
        return nil
    }

    // MARK: Processes

    /// The processes above this one, nearest first, without launchd.
    static func ancestors() -> [Process] {
        var result: [Process] = []
        var pid = getppid()
        while pid > 1, result.count < 32, let info = info(pid) {
            result.append(info.process)
            pid = info.parent
        }
        return result
    }

    private static func info(_ pid: Int32) -> (process: Process, parent: Int32)? {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let terminal = info.kp_eproc.e_tdev
        return (Process(pid: pid, name: name, terminal: terminal == -1 ? nil : terminal), info.kp_eproc.e_ppid)
    }

    /// A process's arguments; empty if they can't be read (only the user's own processes can).
    private static func arguments(_ pid: Int32) -> [String] {
        var query = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&query, UInt32(query.count), nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, UInt32(query.count), &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        return parseArguments(Array(buffer.prefix(size)))
    }

    /// KERN_PROCARGS2: the count, the program's path, padding, then each argument, all ending in 0.
    /// The environment follows and is left alone.
    static func parseArguments(_ bytes: [UInt8]) -> [String] {
        guard bytes.count > 4 else { return [] }
        let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var i = 4
        while i < bytes.count, bytes[i] != 0 { i += 1 }
        while i < bytes.count, bytes[i] == 0 { i += 1 }
        var result: [String] = []
        while result.count < count, i < bytes.count {
            let end = bytes[i...].firstIndex(of: 0) ?? bytes.count
            result.append(String(decoding: bytes[i..<end], as: UTF8.self))
            i = end + 1
        }
        return result
    }
}
