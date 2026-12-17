// Reads the user's shell environment (including ~/.zshrc exports such as API keys) without
// writing it anywhere: an interactive zsh prints `env -0` between two markers on a pipe, and the
// result stays in memory only.

import Foundation

enum ShellEnvironment {
    private static let begin = Data("__SONIC_BOOM_ENV_BEGIN__\u{0}".utf8)
    private static let end = Data("__SONIC_BOOM_ENV_END__\u{0}".utf8)

    /// Blocks the calling thread for up to `timeout` seconds; call it off the main thread.
    /// Returns nil if zsh can't start, hangs past the timeout, or prints no environment.
    static func capture(shell path: String = "/bin/zsh", timeout: TimeInterval = 10) -> [String: String]? {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: path)
        // Markers delimit the payload, so anything a zshrc prints to stdout is ignored.
        shell.arguments = ["-i", "-c",
                           "printf '__SONIC_BOOM_ENV_BEGIN__\\0'; /usr/bin/env -0; printf '__SONIC_BOOM_ENV_END__\\0'"]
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
        return parse(reader.data)
    }

    static func parse(_ data: Data) -> [String: String]? {
        guard let start = data.range(of: begin),
              let stop = data.range(of: end, in: start.upperBound..<data.endIndex) else { return nil }
        var result: [String: String] = [:]
        for entry in data[start.upperBound..<stop.lowerBound].split(separator: 0) {
            guard let text = String(data: Data(entry), encoding: .utf8),
                  let eq = text.firstIndex(of: "=") else { continue }
            result[String(text[..<eq])] = String(text[text.index(after: eq)...])
        }
        return result.isEmpty ? nil : result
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
