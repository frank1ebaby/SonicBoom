// DeepSeek WebSocket TTS client: JSON text messages in, binary 24 kHz 16-bit mono PCM out.
//
//   client → {"event":"text","text":…} (in chunks) → {"event":"finish_text"}
//   server → binary PCM … → {"event":"finish","code":"success"}

import Foundation

struct DeepSeekEngine: PCMEngine {
    let endpoint: URL
    let apiKey: String
    let voice: String
    static let chunkCharacters = 80

    func makeRequest() -> URLRequest {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "voice_id", value: voice),
                                 URLQueryItem(name: "format", value: "pcm"),
                                 URLQueryItem(name: "filter_markdown", value: "false")]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        return request
    }

    /// The text split into JSON messages of at most `chunkCharacters` characters.
    static func textMessages(_ text: String) -> [String] {
        var messages: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            let chunk = rest.prefix(chunkCharacters)
            rest = rest.dropFirst(chunk.count)
            let json = try! JSONSerialization.data(withJSONObject: ["event": "text", "text": String(chunk)])
            messages.append(String(decoding: json, as: UTF8.self))
        }
        return messages
    }

    func synthesize(_ text: String, onAudio: @escaping @Sendable (Data) -> Void) async throws {
        let socket = WebSocket.session.webSocketTask(with: makeRequest())
        socket.maximumMessageSize = 4 * 1024 * 1024
        socket.resume()
        try await withTaskCancellationHandler {
            defer { socket.cancel(with: .normalClosure, reason: nil) }
            for message in Self.textMessages(text) {
                try await WebSocket.send(socket, message)
            }
            try await WebSocket.send(socket, #"{"event":"finish_text"}"#)

            var audioBytes = 0
            while true {
                switch try await WebSocket.receive(socket) {
                case .data(let pcm):
                    if !pcm.isEmpty {
                        audioBytes += pcm.count
                        onAudio(pcm)
                    }
                case .string(let json):
                    let event = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
                    guard event?["event"] as? String == "finish" else {
                        throw SpeechError.protocolError("unexpected control message")
                    }
                    let code = event?["code"] as? String ?? "unknown"
                    guard code == "success" else {
                        // Only known codes are reported: server messages may echo request details.
                        let known = ["invalid_input", "content_filter", "input_timeout", "service_error"]
                        throw SpeechError.server(known.contains(code) ? code : "unknown")
                    }
                    if audioBytes == 0 { throw SpeechError.noAudio }
                    return
                @unknown default:
                    throw SpeechError.protocolError("unknown message kind")
                }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }
}
