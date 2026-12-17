// Doubao v3 bidirectional streaming TTS client (Volcengine cloud). Asks for raw 24 kHz PCM so audio
// can play the moment it arrives.
//
//   client → StartConnection         ← ConnectionStarted
//   client → StartSession{params}    ← SessionStarted
//   client → TaskRequest{text}
//   client → FinishSession           ← audio frames … ← SessionFinished
//   client → FinishConnection

import Foundation

struct DoubaoEngine: PCMEngine {
    let endpoint: URL
    /// Volcengine API key, sent as X-Api-Key.
    let apiKey: String
    let resourceID: String
    let voice: String
    var sampleRate = 24000

    func makeRequest() -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Connect-Id")
        return request
    }

    /// Request body. Keep it minimal: extra fields can mis-route the request.
    func body(event: Int32, text: String? = nil) -> Data {
        var params: [String: Any] = [
            "speaker": voice,
            "audio_params": ["format": "pcm", "sample_rate": sampleRate],
        ]
        if let text { params["text"] = text }
        return try! JSONSerialization.data(withJSONObject: ["event": event, "req_params": params])
    }

    func synthesize(_ text: String, onAudio: @escaping @Sendable (Data) -> Void) async throws {
        let socket = WebSocket.session.webSocketTask(with: makeRequest())
        socket.maximumMessageSize = 16 * 1024 * 1024
        socket.resume()
        try await withTaskCancellationHandler {
            defer { socket.cancel(with: .normalClosure, reason: nil) }
            let session = UUID().uuidString

            try await WebSocket.send(socket, Volc.request(event: Volc.Event.startConnection))
            try await waitFor(Volc.Event.connectionStarted, on: socket)

            try await WebSocket.send(socket, Volc.request(event: Volc.Event.startSession, sessionID: session,
                                                          payload: body(event: Volc.Event.startSession)))
            try await waitFor(Volc.Event.sessionStarted, on: socket)

            try await WebSocket.send(socket, Volc.request(event: Volc.Event.taskRequest, sessionID: session,
                                                          payload: body(event: Volc.Event.taskRequest, text: text)))
            try await WebSocket.send(socket, Volc.request(event: Volc.Event.finishSession, sessionID: session))

            var audioBytes = 0
            while true {
                let frame = try await nextFrame(socket)
                if frame.type == .audioOnlyServer {
                    if !frame.payload.isEmpty {
                        audioBytes += frame.payload.count
                        onAudio(frame.payload)
                    }
                    continue
                }
                if frame.event == Volc.Event.sessionFinished { break }
                if frame.event == Volc.Event.sessionFailed || frame.event == Volc.Event.sessionCanceled {
                    throw SpeechError.server("session \(frame.event!)")
                }
                // Other events (sentence start/end, usage) need no action.
            }
            try? await WebSocket.send(socket, Volc.request(event: Volc.Event.finishConnection))
            if audioBytes == 0 { throw SpeechError.noAudio }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    private func nextFrame(_ socket: URLSessionWebSocketTask) async throws -> Volc.Frame {
        let message = try await WebSocket.receive(socket)
        guard case .data(let data) = message else {
            throw SpeechError.protocolError("unexpected text message")
        }
        let frame: Volc.Frame
        do { frame = try Volc.decode(data) } catch {
            throw SpeechError.protocolError("\(error)")
        }
        if frame.type == .error {
            throw SpeechError.server("code \(frame.errorCode ?? 0)")
        }
        return frame
    }

    private func waitFor(_ event: Int32, on socket: URLSessionWebSocketTask) async throws {
        while true {
            let frame = try await nextFrame(socket)
            if frame.event == event { return }
            if frame.event == Volc.Event.connectionFailed || frame.event == Volc.Event.sessionFailed {
                throw SpeechError.server("event \(frame.event!)")
            }
        }
    }
}
