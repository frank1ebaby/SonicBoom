// Timings-only speech log (~/.sonic-boom/logs/speech.log): engine, voice, length, delays and
// outcome. Never the spoken text. Past `maxBytes` it moves to speech.log.1 (one old file kept).

import Foundation

final class SpeechLog: @unchecked Sendable {
    let url: URL
    let maxBytes: Int
    private let queue = DispatchQueue(label: "sonic-boom.speech-log")

    init(url: URL = SonicBoomHome().speechLogURL, maxBytes: Int = 1_000_000) {
        self.url = url
        self.maxBytes = maxBytes
    }

    func write(_ fields: KeyValuePairs<String, String>) {
        let stamp = Self.formatter.string(from: Date())
        let line = stamp + " " + fields.map { "\($0.key)=\($0.value)" }.joined(separator: " ") + "\n"
        queue.async { [url, maxBytes] in
            let manager = FileManager.default
            SonicBoomHome.ensurePrivateFolder(url.deletingLastPathComponent())
            let size = (try? manager.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            if size >= maxBytes {
                let old = url.appendingPathExtension("1")
                try? manager.removeItem(at: old)
                try? manager.moveItem(at: url, to: old)
            }
            if !manager.fileExists(atPath: url.path) {
                manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    /// Waits for queued writes (tests).
    func flush() { queue.sync {} }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
