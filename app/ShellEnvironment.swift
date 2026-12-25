// Reads the user's shell environment (including ~/.zshrc exports such as API keys) without
// writing it anywhere: an interactive zsh prints `env -0` between two markers on a pipe, and the
// result stays in memory only. Only the variables the caller names are kept; everything else in
// the user's environment (other tokens, passwords) is dropped while parsing.

import Foundation

enum ShellEnvironment {
    private static let begin = Data("__SONIC_BOOM_ENV_BEGIN__\u{0}".utf8)
    private static let end = Data("__SONIC_BOOM_ENV_END__\u{0}".utf8)

    /// Blocks the calling thread for up to `timeout` seconds; call it off the main thread.
    /// Returns nil if zsh can't start, hangs past the timeout, or prints no environment; otherwise
    /// only the variables in `names` (possibly none).
    static func capture(keeping names: Set<String>, shell path: String = "/bin/zsh", login: Bool = false,
                        environment: [String: String]? = nil, timeout: TimeInterval = 10) -> [String: String]? {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: path)
        // Markers delimit the payload, so anything a zshrc prints to stdout is ignored.
        shell.arguments = (login ? ["-l"] : []) + ["-i", "-c",
                           "printf '__SONIC_BOOM_ENV_BEGIN__\\0'; /usr/bin/env -0; printf '__SONIC_BOOM_ENV_END__\\0'"]
        if let environment { shell.environment = environment }
        let pipe = Pipe()
        shell.standardInput = FileHandle.nullDevice
        shell.standardOutput = pipe
        shell.standardError = FileHandle.nullDevice
        do { try shell.run() } catch { return nil }

        // Read until the end marker, not until EOF: a background job started by a zshrc can keep
        // the pipe open long after zsh exits.
        let reader = Reader(handle: pipe.fileHandleForReading)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            reader.readUntil(end)
            done.signal()
        }
        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
        if shell.isRunning { shell.terminate() }
        guard !timedOut else { return nil }
        return parse(reader.data, keeping: names)
    }

    /// The PATH a new Terminal window gets: a login shell, started without this app's own variables.
    /// An app opened from a terminal or by an agent inherits their PATH, which says nothing about
    /// a new window (0.10.1, R3-01). Blocks like `capture`; nil if zsh can't be read.
    static func newWindowPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        var plain = environment.filter { ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG"].contains($0.key) }
        plain["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        plain["TERM"] = "xterm-256color"
        return capture(keeping: ["PATH"], login: true, environment: plain)?["PATH"]
    }

    /// The variables in `names`, from a payload between the markers; nil if the payload is missing
    /// or empty. Unwanted entries are never turned into strings.
    static func parse(_ data: Data, keeping names: Set<String>) -> [String: String]? {
        guard let start = data.range(of: begin),
              let stop = data.range(of: end, in: start.upperBound..<data.endIndex) else { return nil }
        let entries = data[start.upperBound..<stop.lowerBound].split(separator: 0)
        guard !entries.isEmpty else { return nil }
        var result: [String: String] = [:]
        for entry in entries {
            guard let eq = entry.firstIndex(of: UInt8(ascii: "=")),
                  let name = String(data: Data(entry[entry.startIndex..<eq]), encoding: .utf8),
                  names.contains(name),
                  let value = String(data: Data(entry[(eq + 1)...]), encoding: .utf8) else { continue }
            result[name] = value
        }
        return result
    }

    /// The variables in `names` from an environment already in memory (the fallback when zsh
    /// can't be read).
    static func keeping(_ names: Set<String>, from environment: [String: String]) -> [String: String] {
        environment.filter { names.contains($0.key) }
    }

    /// Accumulates pipe output on one background thread; read `data` only after it finishes.
    private final class Reader: @unchecked Sendable {
        private let handle: FileHandle
        private(set) var data = Data()

        init(handle: FileHandle) { self.handle = handle }

        func readUntil(_ marker: Data) {
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { return }  // EOF
                data.append(chunk)
                if let start = data.range(of: ShellEnvironment.begin),
                   data.range(of: marker, in: start.upperBound..<data.endIndex) != nil { return }
            }
        }
    }
}
