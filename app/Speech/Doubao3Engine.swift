// Doubao Seed-TTS 3.0 streaming client (Volcengine, 0.8.0). JSON text messages both ways; asks for
// raw 24 kHz PCM, which arrives base64-encoded in "audio" events. Only 3.0 voices work here; 2.0 and
// 1.0 voices stay on DoubaoEngine.
//
//   wss://…/api/v3/text-to-speech/{voice_id}/streaming-input   (X-Api-Key)
//   client → init           ← ready
//   client → text, close    ← audio … ← final (TTS_STREAM_FINAL_REASON_CLOSED)

import Foundation

struct Doubao3Engine: PCMEngine {
    /// The base address, without the voice: `…/api/v3/text-to-speech`.
    let endpoint: URL
    /// Volcengine API key, sent as X-Api-Key (the same key as Doubao 2.0).
    let apiKey: String
    let voice: String
    var model = "doubao-seed-tts-3.0"
    var sampleRate = 24000

    /// Shown when 3.0 refuses the voice: most likely a 2.0 or 1.0 voice ID.
    static let voiceHint = "Doubao cloud only supports 3.0 voices. To use the legacy 2.0 and 1.0 voices, switch the engine to Doubao cloud (2.0)."

    /// The 2.0 engine's counterpart, shown in its Voice ID "?".
    static let legacyHint = "Doubao cloud (2.0) supports the legacy 2.0 and 1.0 voices. For 3.0 voices, switch the engine to Doubao cloud."

    /// Error codes that mean "this voice can't be used here". A 2.0 voice, or an unknown one, gets
    /// "forbidden" (checked 2026-12-20: "resource ID is mismatched with speaker related resource");
    /// once the socket is open the key is fine, so a forbidden error event is about the voice. A key
    /// without 3.0 is refused earlier, at the handshake (HTTP 403, handshakeError).
    static let voiceCodes: Set<String> = ["invalid_voice_id", "voice_not_found", "voice_access_denied", "forbidden"]

    /// Error codes from the 3.0 docs. Only these are reported: the message text is never shown, as
    /// it could echo request details.
    static let knownCodes: Set<String> = voiceCodes.union([
        "invalid_parameters", "missing_required_field", "invalid_voice_settings", "unsupported_model",
        "text_too_long", "empty_text", "invalid_text", "invalid_output_format", "bad_request",
        "malformed_json", "invalid_content_type", "request_too_large", "invalid_api_key",
        "missing_api_key", "invalid_authorization_header", "unauthorized", "insufficient_credits",
        "forbidden", "insufficient_permissions", "model_access_denied", "model_not_found",
        "pronunciation_dictionary_not_found", "rate_limit_exceeded", "concurrent_limit_exceeded",
        "internal_error",
    ])

    /// The voice goes into the path as one encoded segment.
    func url() -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/;?#%")
        let segment = voice.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        var base = components.percentEncodedPath
        if base.hasSuffix("/") { base.removeLast() }
        components.percentEncodedPath = base + "/" + segment + "/streaming-input"
        return components.url!
    }

    func makeRequest() -> URLRequest {
        var request = URLRequest(url: url(), timeoutInterval: 20)
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Request-Id")
        return request
    }

    /// The `init` event. Inline tags are off so "[…]" in the text is read, not acted on.
    func initMessage() -> String {
        let event: [String: Any] = [
            "event": "init",
            "model_id": model,
            "output_format": ["format": "pcm", "sample_rate": sampleRate],
            "enable_inline_tag": false,
        ]
        return Self.json(event)
    }

    static func textMessage(_ text: String) -> String { json(["event": "text", "content": text]) }
    static let closeMessage = #"{"event":"close"}"#

    private static func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    /// The error a server "error" event stands for.
    static func error(from event: [String: Any]) -> SpeechError {
        let code = (event["error"] as? [String: Any])?["code"] as? String ?? "unknown"
        if voiceCodes.contains(code) { return .voiceRefused(code, hint: voiceHint) }
        return .server(knownCodes.contains(code) ? code : "unknown")
    }

    /// A refused handshake: the server answers with an HTTP status instead of opening the socket,
    /// and URLSession only says -1011. The status says enough to act on.
    static func handshakeError(status: Int) -> SpeechError {
        switch status {
        case 401: return .server("HTTP 401: check the Doubao API key")
        case 403: return .server("HTTP 403: this key can't use Seed-TTS 3.0 yet; enable it in the Volcengine console")
        case 402: return .server("HTTP 402: insufficient credits")
        case 404: return .voiceRefused("HTTP 404", hint: voiceHint)
        case 429: return .server("HTTP 429: rate limited")
        default: return .server("HTTP \(status)")
        }
    }

    func synthesize(_ text: String, onAudio: @escaping @Sendable (Data) -> Void) async throws {
        guard !voice.isEmpty else { throw SpeechError.invalidConfig("voice ID") }
        let socket = WebSocket.session.webSocketTask(with: makeRequest())
        socket.maximumMessageSize = 16 * 1024 * 1024
        socket.resume()
        do {
            try await run(text, on: socket, onAudio: onAudio)
        } catch SpeechError.transport(let what) {
            if let status = (socket.response as? HTTPURLResponse)?.statusCode, status != 101 {
                throw Self.handshakeError(status: status)
            }
            throw SpeechError.transport(what)
        }
    }

    private func run(_ text: String, on socket: URLSessionWebSocketTask,
                     onAudio: @escaping @Sendable (Data) -> Void) async throws {
        try await withTaskCancellationHandler {
            defer { socket.cancel(with: .normalClosure, reason: nil) }

            try await WebSocket.send(socket, initMessage())
            while try await nextEvent(socket)["event"] as? String != "ready" {}

            try await WebSocket.send(socket, Self.textMessage(text))
            try await WebSocket.send(socket, Self.closeMessage)

            var audioBytes = 0
            while true {
                let event = try await nextEvent(socket)
                switch event["event"] as? String {
                case "audio":
                    guard let encoded = event["audio"] as? String, let pcm = Data(base64Encoded: encoded) else {
                        throw SpeechError.protocolError("bad audio chunk")
                    }
                    if !pcm.isEmpty {
                        audioBytes += pcm.count
                        onAudio(pcm)
                    }
                case "final" where event["reason"] as? String == "TTS_STREAM_FINAL_REASON_CLOSED":
                    if audioBytes == 0 { throw SpeechError.noAudio }
                    return
                default:
                    continue // ready, alignment, a flushed batch: nothing to do
                }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    /// The next JSON event; an "error" event is thrown.
    private func nextEvent(_ socket: URLSessionWebSocketTask) async throws -> [String: Any] {
        guard case .string(let text) = try await WebSocket.receive(socket) else {
            throw SpeechError.protocolError("unexpected binary message")
        }
        guard let event = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            throw SpeechError.protocolError("unreadable message")
        }
        if event["event"] as? String == "error" { throw Self.error(from: event) }
        return event
    }
}
