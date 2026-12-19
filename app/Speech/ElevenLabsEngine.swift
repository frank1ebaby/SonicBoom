// ElevenLabs text-to-speech over its "stream-input" WebSocket (0.9.0):
// wss://api.elevenlabs.io/v1/text-to-speech/{voice_id}/stream-input?model_id=…&output_format=pcm_24000
// with the key in the `xi-api-key` header. Client sends `{"text":" "}` to open, the text with
// `flush`, then `{"text":""}` to finish; the server sends `{"audio": base64}` chunks of 24 kHz
// 16-bit little-endian mono PCM and then `{"isFinal": true}`. v3/v4 models use a different
// WebSocket (Text to Dialogue) and aren't supported here.
//
// ElevenLabs doesn't document its error messages, so only recognised kinds are reported, never
// the server's own text (it can echo the request).

import Foundation

/// The models offered for ElevenLabs. The same voice IDs work with both.
enum ElevenLabsModel: String, CaseIterable, Identifiable, Sendable {
    case flash = "eleven_flash_v2_5"
    case multilingual = "eleven_multilingual_v2"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .flash: return "Flash v2.5"
        case .multilingual: return "Multilingual v2"
        }
    }

    var note: String {
        switch self {
        case .flash: return "Fastest, half the price; 32 languages"
        case .multilingual: return "Richer delivery; 29 languages"
        }
    }

    static let standard = ElevenLabsModel.flash
}

struct ElevenLabsEngine: PCMEngine {
    let endpoint: URL
    let apiKey: String
    let voice: String
    var model: ElevenLabsModel = .standard
    let sampleRate = 24000

    static let voiceHint = "Check the voice ID in Settings ▸ Voices. Free ElevenLabs accounts can't use Voice Library voices through the API; use one of your own voices (My Voices)."

    /// The voice goes into the path as one encoded segment; model and format are query items.
    func url() -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/;?#%")
        let segment = voice.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        var base = components.percentEncodedPath
        if base.hasSuffix("/") { base.removeLast() }
        components.percentEncodedPath = base + "/" + segment + "/stream-input"
        components.queryItems = [
            URLQueryItem(name: "model_id", value: model.rawValue),
            URLQueryItem(name: "output_format", value: "pcm_\(sampleRate)"),
        ]
        return components.url!
    }

    func makeRequest() -> URLRequest {
        var request = URLRequest(url: url(), timeoutInterval: 20)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        return request
    }

    /// Opens the stream: the docs require a single space as the first text.
    static let openMessage = #"{"text":" "}"#
    /// The whole message at once, flushed so generation starts without waiting for more text.
    /// The docs ask for text to end with a space.
    static func textMessage(_ text: String) -> String {
        let body: [String: Any] = ["text": text.hasSuffix(" ") ? text : text + " ", "flush": true]
        return String(decoding: try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]), as: UTF8.self)
    }
    /// An empty text ends the stream.
    static let closeMessage = #"{"text":""}"#

    /// What an error from ElevenLabs is about, judged from its message, error field or close
    /// reason. Only these kinds are shown; the text itself never is.
    static func classify(_ text: String) -> SpeechError? {
        let t = text.lowercased()
        if t.contains("api key") || t.contains("api_key") || t.contains("unauthorized") || t.contains("authenticat") {
            return .server("check the ElevenLabs API key")
        }
        if t.contains("quota") || t.contains("credits") || t.contains("character limit") {
            return .server("ElevenLabs quota used up for this month")
        }
        if t.contains("voice") { return .voiceRefused("voice not available", hint: voiceHint) }
        if t.contains("model") { return .server("this ElevenLabs model isn't available to your account") }
        if t.contains("output_format") || t.contains("format") {
            return .server("this audio format isn't available on your ElevenLabs plan")
        }
        if t.contains("rate") || t.contains("concurren") || t.contains("too many") {
            return .server("ElevenLabs rate limit; try again shortly")
        }
        return nil
    }

    /// A refused handshake: URLSession only reports -1011, so explain the HTTP status.
    static func handshakeError(status: Int) -> SpeechError {
        switch status {
        case 401: return .server("HTTP 401: check the ElevenLabs API key")
        case 402: return .server("HTTP 402: ElevenLabs quota used up for this month")
        case 403: return .server("HTTP 403: this ElevenLabs key isn't allowed to use text to speech")
        case 404: return .voiceRefused("HTTP 404", hint: voiceHint)
        case 429: return .server("HTTP 429: ElevenLabs rate limit; try again shortly")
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
            // The server closed the socket: its close reason says why.
            if socket.closeCode != .invalid {
                let reason = socket.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
                throw Self.classify(reason) ?? .server("closed (code \(socket.closeCode.rawValue))")
            }
            throw SpeechError.transport(what)
        }
    }

    private func run(_ text: String, on socket: URLSessionWebSocketTask,
                     onAudio: @escaping @Sendable (Data) -> Void) async throws {
        try await withTaskCancellationHandler {
            defer { socket.cancel(with: .normalClosure, reason: nil) }

            try await WebSocket.send(socket, Self.openMessage)
            try await WebSocket.send(socket, Self.textMessage(text))
            try await WebSocket.send(socket, Self.closeMessage)

            var audioBytes = 0
            while true {
                let message = try await nextMessage(socket)
                if let encoded = message["audio"] as? String {
                    guard let pcm = Data(base64Encoded: encoded) else {
                        throw SpeechError.protocolError("bad audio chunk")
                    }
                    if !pcm.isEmpty {
                        audioBytes += pcm.count
                        onAudio(pcm)
                    }
                }
                if message["isFinal"] as? Bool == true {
                    if audioBytes == 0 { throw SpeechError.noAudio }
                    return
                }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    /// The next JSON message; one that carries an error (and no audio) is thrown.
    private func nextMessage(_ socket: URLSessionWebSocketTask) async throws -> [String: Any] {
        guard case .string(let text) = try await WebSocket.receive(socket) else {
            throw SpeechError.protocolError("unexpected binary message")
        }
        guard let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            throw SpeechError.protocolError("unreadable message")
        }
        if message["audio"] == nil || message["audio"] is NSNull, message["isFinal"] == nil,
           message["error"] != nil || message["message"] != nil {
            let parts = [message["error"], message["message"], message["code"]].compactMap { $0.map { "\($0)" } }
            throw Self.classify(parts.joined(separator: " ")) ?? .server("ElevenLabs refused the request")
        }
        return message
    }
}

/// Looks up a voice's name with the same key (0.9.0): `GET /v1/voices/{voice_id}`.
enum ElevenLabsVoices {
    static let base = URL(string: "https://api.elevenlabs.io/v1/voices")!

    enum LookupError: Error, Equatable {
        case badKey, noVoicesPermission, notFound, failed(String)

        var message: String {
            switch self {
            // A refused lookup is usually a key without Voices: Read; speaking may still work (0.9.1).
            case .badKey: return "ElevenLabs refused the lookup: check the key, and that it has Voices: Read access."
            case .noVoicesPermission: return "This ElevenLabs key can't read voices: give it Voices: Read access, or type a name yourself."
            case .notFound: return "ElevenLabs has no voice with that ID for your account."
            case .failed(let what): return "Couldn't reach ElevenLabs (\(what))."
            }
        }
    }

    static func request(_ id: String, apiKey: String, base: URL = base) -> URLRequest {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/;?#%")
        let segment = id.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = components.percentEncodedPath + "/" + segment
        var request = URLRequest(url: components.url!, timeoutInterval: 10)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// The voice's name, trimmed and capped; nil if the answer has none.
    static func name(from data: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = object["name"] as? String else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : String(name.prefix(VoiceNames.maxLength))
    }

    /// What an answer means: the name, or why there isn't one.
    static func result(status: Int, data: Data) -> Result<String?, LookupError> {
        switch status {
        case 200: return .success(name(from: data.prefix(1_000_000)))
        case 401, 403:
            // ElevenLabs names a missing permission in the answer (e.g. "missing_permissions").
            let body = String(decoding: data.prefix(10_000), as: UTF8.self).lowercased()
            return .failure(body.contains("permission") ? .noVoicesPermission : .badKey)
        case 400, 404, 422: return .failure(.notFound)
        default: return .failure(.failed("HTTP \(status)"))
        }
    }

    static func lookup(_ id: String, apiKey: String, base: URL = base) async -> Result<String?, LookupError> {
        do {
            let (data, response) = try await WebSocket.session.data(for: request(id, apiKey: apiKey, base: base))
            return result(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            let ns = error as NSError
            return .failure(.failed("\(ns.domain) \(ns.code)"))
        }
    }
}
