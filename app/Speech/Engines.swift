// Shared engine types: which engines exist, how they're configured from the environment, and the
// errors they report.

import Foundation

enum EngineKind: String, CaseIterable, Identifiable, Sendable {
    case cloud, deepseek, say

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cloud: return "Doubao cloud"
        case .deepseek: return "DeepSeek cloud"
        case .say: return "macOS built-in voice"
        }
    }

    var note: String {
        switch self {
        case .cloud: return "Sends text to Volcengine (billed)"
        case .deepseek: return "Sends text to DeepSeek (billed)"
        case .say: return "Uses the built-in say command"
        }
    }

    /// Used when the voice box is blank.
    /// Voices that are always offered: first in Settings ▸ Voices (no Remove) and in the window's
    /// Voice ID list. The first is the one used when nothing was ever chosen.
    var builtInVoices: [String] {
        switch self {
        case .cloud: return [defaultVoice]
        case .deepseek: return ["stella", "tide"]
        case .say: return []
        }
    }

    var defaultVoice: String {
        switch self {
        case .cloud: return "zh_female_vv_uranus_bigtts"
        case .deepseek: return "stella"
        case .say: return ""
        }
    }
}

/// A streaming text-to-speech engine: calls `onAudio` with 24 kHz 16-bit mono PCM chunks as they
/// arrive and returns once the service says it's done. Cancelling the task stops it promptly.
protocol PCMEngine: Sendable {
    func synthesize(_ text: String, onAudio: @escaping @Sendable (Data) -> Void) async throws
}

enum SpeechError: Error, CustomStringConvertible {
    case missingCredentials(String)
    case invalidConfig(String)
    case server(String)
    case protocolError(String)
    case transport(String)
    case noAudio
    case stalled(String)
    case tooMuchAudio(Int)
    case playback(String)

    /// Short, secret-free label for logs and the status line.
    var description: String {
        switch self {
        case .missingCredentials(let what): return "missing \(what)"
        case .invalidConfig(let what): return "invalid \(what)"
        case .server(let code): return "server error \(code)"
        case .protocolError(let what): return "protocol error: \(what)"
        case .transport(let what): return "connection failed (\(what))"
        case .noAudio: return "no audio returned"
        case .stalled(let what): return what
        case .tooMuchAudio(let bytes): return "too much audio (over \(bytes / 1_000_000) MB)"
        case .playback(let what): return "playback failed (\(what))"
        }
    }
}

enum EngineFactory {
    static let cloudURL = "wss://openspeech.bytedance.com/api/v3/tts/bidirection"
    static let deepSeekURL = "wss://api.deepseek.com/v1/tools/tts"

    /// Builds the engine for `kind` from the user's environment (credentials stay in memory).
    static func make(_ kind: EngineKind, voice: String, environment env: [String: String]) throws -> PCMEngine {
        func value(_ name: String) -> String? {
            let v = env[name]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return v.isEmpty ? nil : v
        }
        switch kind {
        case .cloud:
            // Volcengine authenticates with one API key (0.4.1); the old app key + access key pair
            // is no longer read.
            guard let key = value("DOUBAO_API_KEY") else {
                throw SpeechError.missingCredentials("DOUBAO_API_KEY")
            }
            return DoubaoEngine(endpoint: URL(string: cloudURL)!, apiKey: key,
                                resourceID: value("DOUBAO_RESOURCE_ID") ?? "seed-tts-2.0", voice: voice)
        case .deepseek:
            guard let key = value("DEEPSEEK_API_KEY") else { throw SpeechError.missingCredentials("DEEPSEEK_API_KEY") }
            guard ["stella", "tide"].contains(voice) else { throw SpeechError.invalidConfig("DeepSeek voice (stella or tide)") }
            return DeepSeekEngine(endpoint: URL(string: deepSeekURL)!, apiKey: key, voice: voice)
        case .say:
            throw SpeechError.invalidConfig("say is not a streaming engine")
        }
    }
}

/// Shared WebSocket helpers.
enum WebSocket {
    /// In-memory only: no disk cache or cookie store (the default session writes both to ~/Library).
    static let session = URLSession(configuration: .ephemeral)

    static func send(_ task: URLSessionWebSocketTask, _ data: Data) async throws {
        do { try await task.send(.data(data)) } catch { throw transport(error) }
    }

    static func send(_ task: URLSessionWebSocketTask, _ text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw transport(error) }
    }

    static func receive(_ task: URLSessionWebSocketTask) async throws -> URLSessionWebSocketTask.Message {
        do { return try await task.receive() } catch { throw transport(error) }
    }

    /// Maps a URLSession failure to a label without the URL or headers.
    static func transport(_ error: Error) -> Error {
        if error is CancellationError { return error }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return CancellationError() }
        if Task.isCancelled { return CancellationError() }
        return SpeechError.transport("\(ns.domain) \(ns.code)")
    }
}
