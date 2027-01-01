// Silent tests for the native engine: text cleaning, Doubao frames, both engines against local mock
// servers, the speech controller (barge-in, mute, retry, fallback, log), the CLI ↔ app socket, and
// the built `boom` executable. Nothing reaches a real service or the speakers.
//
// Run: tests/run_engine_tests.sh

import Foundation
import Network

// MARK: - Tiny test runner

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("  FAIL \(message) (\(file):\(line))")
    }
}

func section(_ name: String) { print("• \(name)") }

// MARK: - Fakes

final class SilentSink: AudioSink, @unchecked Sendable {
    let lock = NSLock()
    var bytes = Data()
    var stopped = false
    var finishDelay: UInt64 = 0
    func enqueue(_ pcm: Data) throws { lock.withLock { bytes.append(pcm) } }
    func finish() async { if finishDelay > 0 { try? await Task.sleep(nanoseconds: finishDelay) } }
    func stop() { lock.withLock { stopped = true } }
}

/// Scripted engine: each call pops the next behaviour.
final class FakeEngine: PCMEngine, @unchecked Sendable {
    enum Step { case audio(Int), fail(SpeechError), audioThenFail(SpeechError), hang, audioThenHang,
                drip(chunks: Int, every: UInt64) }
    let lock = NSLock()
    var steps: [Step]
    var texts: [String] = []
    init(_ steps: [Step]) { self.steps = steps }

    func synthesize(_ text: String, onAudio: @escaping @Sendable (Data) -> Void) async throws {
        let step: Step = lock.withLock {
            texts.append(text)
            return steps.isEmpty ? .audio(10) : steps.removeFirst()
        }
        switch step {
        case .audio(let n): onAudio(Data(repeating: 1, count: n))
        case .fail(let e): throw e
        case .audioThenFail(let e): onAudio(Data(repeating: 1, count: 4)); throw e
        case .hang:
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 10_000_000) }
            throw CancellationError()
        case .audioThenHang:
            onAudio(Data(repeating: 1, count: 4))
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 10_000_000) }
            throw CancellationError()
        case .drip(let chunks, let every):
            for _ in 0..<chunks {
                try await Task.sleep(nanoseconds: every)
                onAudio(Data(repeating: 1, count: 2))
            }
        }
    }
}

final class Recorder: @unchecked Sendable {
    let lock = NSLock()
    var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
}

// MARK: - Mock WebSocket server (Network framework)

final class MockServer: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "mock-server")
    var port: UInt16 { listener.port!.rawValue }
    let headers = Recorder()
    let received = Recorder()
    /// Called with each binary/text message; returns replies (binary Data or text String).
    var onMessage: (Data, Bool) -> [Any] = { _, _ in [] }

    init() throws {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        let headers = self.headers
        ws.setClientRequestHandler(DispatchQueue(label: "mock-hs")) { _, requestHeaders in
            for h in requestHeaders { headers.add("\(h.name.lowercased())=\(h.value)") }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: params, on: .any)
        listener.newConnectionHandler = { [weak self] conn in self?.serve(conn) }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }

    private func serve(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn)
    }

    private func receive(_ conn: NWConnection) {
        conn.receiveMessage { [weak self] content, context, _, error in
            guard let self, error == nil, let content else { return }
            let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if meta?.opcode == .close { return }
            let isText = meta?.opcode == .text
            if isText { self.received.add(String(decoding: content, as: UTF8.self)) }
            for reply in self.onMessage(content, isText) {
                let (data, opcode): (Data, NWProtocolWebSocket.Opcode) =
                    reply is String ? (Data((reply as! String).utf8), .text) : (reply as! Data, .binary)
                let m = NWProtocolWebSocket.Metadata(opcode: opcode)
                conn.send(content: data, contentContext: .init(identifier: "r", metadata: [m]), completion: .idempotent)
            }
            self.receive(conn)
        }
    }

    func stop() { listener.cancel() }
}

func serverFrame(_ event: Int32, session: String? = nil, payload: Data = Data("{}".utf8),
                 type: Volc.MessageType = .fullServerResponse) -> Data {
    Volc.encode(Volc.Frame(type: type, flags: Volc.flagWithEvent, event: event, sessionID: session,
                           connectID: [50, 51, 52].contains(event) ? "conn-1" : nil, payload: payload))
}

// MARK: - Tests

func testTextCleaner() {
    section("Text cleaner")
    check(TextCleaner.clean("## Title\n\n**Bold** and _it_ `code`") == "Title Bold and it code", "markdown removed")
    check(TextCleaner.clean("See [the docs](https://x.io/a) now") == "See the docs now", "link text kept")
    check(TextCleaner.clean("Go to https://example.com/x?y=1 please") == "Go to link please", "bare URL")
    check(TextCleaner.clean("Before\n```swift\nlet x = 1\n```\nAfter") == "Before After", "code block dropped")
    check(TextCleaner.clean("- one\n- two\n1. three") == "one two three", "lists")
    check(TextCleaner.clean("Done 🚀✅") == "Done", "emoji")
    check(TextCleaner.clean("| a | b |\n|---|---|\n| 1 | 2 |") == "a b 1 2", "tables")
    check(TextCleaner.clean("你好，**世界**") == "你好，世界", "Chinese kept")
    check(TextCleaner.clean("   \n ``` x ``` ") == "", "nothing left")

    section("Text cleaner: emoji")
    let cases: [(String, String, String)] = [
        ("Done 🚀✅ great 👍🏽 team 👨‍👩‍👧 flag 🇨🇳", "Done great team flag", "skin tones, families, flags in one piece"),
        ("Love it ❤️ and 1️⃣ first, ⭐ star, ⏰ alarm", "Love it and first, star, alarm", "text-style emoji, keycaps"),
        ("Done 🚀, next", "Done, next", "no space left before a comma"),
        ("还有😀表情。", "还有表情。", "no gap inside Chinese"),
        ("Plain 1, # and © stay", "Plain 1, # and © stay", "digits, # and © are not emoji"),
        ("🎉🎉🎉", "", "emoji only"),
        // code words
        ("Edit my_file_name.py and run snake_case_function()", "Edit my file name.py and run snake case function",
         "snake_case read as words"),
        ("Path: ~/projects/app and ~~strike~~ ~tilde~", "Path: ~/projects/app and strike tilde", "~ kept in paths"),
        ("__bold__ and _italic_ stay emphasis", "bold and italic stay emphasis", "underscore emphasis removed"),
        ("C++ and C# and node.js and .NET", "C++ and C# and node.js and .NET", "language names kept"),
        // HTML and markdown extras
        ("Use <br> or <details><summary>More</summary></details>", "Use or More", "HTML tags"),
        ("A List<String> and Vec<u8>", "A List<String> and Vec<u8>", "generic types are not tags"),
        ("<!-- hidden\nnote --> visible", "visible", "HTML comments"),
        ("AT&amp;T &lt;tag&gt; &quot;hi&quot; &#39;x&#39; &#x4E2D; &bogus;", "AT&T <tag> \"hi\" 'x' 中 &bogus;", "entities"),
        ("- [ ] todo item\n- [x] done item", "todo item done item", "task checkboxes"),
        ("Footnote[^1] here\n[^1]: the note", "Footnote here the note", "footnote marks"),
        // symbols
        ("Box ┌──┐ │ok│ └──┘ drawn", "Box ok drawn", "box drawing"),
        ("Bullets • one · two ◦ three ▪ four", "Bullets one two three four", "bullet dots"),
        ("Zero\u{200B}width\u{FEFF} soft\u{00AD}hyphen", "Zerowidth softhyphen", "zero-width characters"),
        ("Wow!!! Really??? Wait.......", "Wow! Really? Wait...", "repeated ! ? and dots"),
        ("a ---- b ==== c #### d @@@@ e", "a b c d e", "symbol runs"),
        ("Fancy “quotes” — and … kept, 30°C 50% $5.99", "Fancy “quotes” — and … kept, 30°C 50% $5.99", "ordinary punctuation kept"),
    ]
    for (input, expected, name) in cases {
        let got = TextCleaner.clean(input)
        check(got == expected, "\(name) (got \(got.debugDescription))")
    }
}

func testVolcFrames() {
    section("Doubao frames")
    let start = Volc.request(event: Volc.Event.startConnection)
    check(start == Data([0x11, 0x14, 0x10, 0x00, 0, 0, 0, 1, 0, 0, 0, 2, 0x7B, 0x7D]), "StartConnection bytes")

    let session = Volc.request(event: Volc.Event.startSession, sessionID: "ab", payload: Data("{}".utf8))
    check(session == Data([0x11, 0x14, 0x10, 0x00, 0, 0, 0, 100, 0, 0, 0, 2, 0x61, 0x62, 0, 0, 0, 2, 0x7B, 0x7D]),
          "StartSession bytes")

    let audio = serverFrame(Volc.Event.ttsResponse, session: "s1", payload: Data([1, 2, 3]), type: .audioOnlyServer)
    let decoded = try? Volc.decode(audio)
    check(decoded?.type == .audioOnlyServer && decoded?.event == 352 && decoded?.sessionID == "s1"
          && decoded?.payload == Data([1, 2, 3]), "audio frame round trip")

    let started = try? Volc.decode(serverFrame(Volc.Event.connectionStarted))
    check(started?.connectID == "conn-1" && started?.sessionID == nil, "connection id read, no session id")

    var errorFrame = Data([0x11, 0xF0, 0x10, 0x00, 0, 0, 0x0B, 0xB8])
    errorFrame.append(contentsOf: [0, 0, 0, 2, 0x7B, 0x7D])
    let error = try? Volc.decode(errorFrame)
    check(error?.type == .error && error?.errorCode == 3000, "error frame code")

    check((try? Volc.decode(audio.dropLast(2))) == nil, "truncated frame rejected")
    check((try? Volc.decode(audio + Data([0]))) == nil, "trailing bytes rejected")
    check((try? Volc.decode(Data([0x11]))) == nil, "tiny frame rejected")
}

func testPCMConversion() {
    section("PCM conversion")
    let (a, carry) = PCMPlayer.samples(from: Data([0x00, 0x40, 0xFF]), carry: nil)
    check(a == [0.5] && carry == 0xFF, "odd byte carried")
    let (b, carry2) = PCMPlayer.samples(from: Data([0x7F]), carry: carry)
    check(b.count == 1 && abs(b[0] - Float(Int16(0x7FFF)) / 32768) < 1e-6 && carry2 == nil, "carry joined")
    let (c, _) = PCMPlayer.samples(from: Data([0x00, 0x80]), carry: nil)
    check(c == [-1.0], "negative full scale")
}

func testDoubaoEngine() async {
    section("Doubao engine against a mock server")
    guard let server = try? MockServer() else { check(false, "mock server starts"); return }
    defer { server.stop() }
    let requests = Recorder()
    server.onMessage = { data, _ in
        guard let frame = try? Volc.decode(data) else { return [] }
        requests.add("\(frame.event ?? -1)")
        switch frame.event {
        case Volc.Event.startConnection: return [serverFrame(Volc.Event.connectionStarted)]
        case Volc.Event.startSession:
            requests.add(String(decoding: frame.payload, as: UTF8.self))
            return [serverFrame(Volc.Event.sessionStarted, session: frame.sessionID)]
        case Volc.Event.taskRequest:
            requests.add(String(decoding: frame.payload, as: UTF8.self))
            return []
        case Volc.Event.finishSession:
            let s = frame.sessionID
            return [serverFrame(Volc.Event.ttsSentenceStart, session: s),
                    serverFrame(Volc.Event.ttsResponse, session: s, payload: Data(repeating: 7, count: 3), type: .audioOnlyServer),
                    serverFrame(Volc.Event.ttsResponse, session: s, payload: Data(repeating: 8, count: 5), type: .audioOnlyServer),
                    serverFrame(Volc.Event.sessionFinished, session: s)]
        default: return []
        }
    }
    let url = URL(string: "ws://127.0.0.1:\(server.port)/api/v3/tts/bidirection")!
    let engine = DoubaoEngine(endpoint: url, apiKey: "API",
                              resourceID: "seed-tts-2.0", voice: "voice_x")
    let audio = Recorder()
    do {
        try await engine.synthesize("你好 world") { audio.add($0.map { String($0) }.joined(separator: ",")) }
        check(audio.all == ["7,7,7", "8,8,8,8,8"], "audio chunks delivered in order")
    } catch { check(false, "synthesize succeeds: \(error)") }
    let all = requests.all
    check(all.first == "1" && all.contains("100") && all.contains("200") && all.contains("102"), "event sequence \(all)")
    check(all.contains { $0.contains("\"format\":\"pcm\"") && $0.contains("\"speaker\":\"voice_x\"") }, "asks for PCM and the voice")
    check(all.contains { $0.contains("你好 world") }, "text sent in TaskRequest")
    try? await Task.sleep(nanoseconds: 100_000_000)
    check(requests.all.contains("2"), "FinishConnection sent")
    let h = server.headers.all
    check(h.contains("x-api-key=API") && h.contains("x-api-resource-id=seed-tts-2.0")
          && !h.contains { $0.hasPrefix("x-api-app-") || $0.hasPrefix("x-api-access-") },
          "only the API key and resource ID are sent")

    // Server error frame → server error.
    server.onMessage = { _, _ in
        var f = Data([0x11, 0xF0, 0x10, 0x00, 0, 0, 0x0B, 0xB8]); f.append(contentsOf: [0, 0, 0, 2, 0x7B, 0x7D]); return [f]
    }
    do { try await engine.synthesize("x") { _ in }; check(false, "error frame throws") } catch {
        check((error as? SpeechError)?.description == "server error code 3000", "error code reported: \(error)")
    }
    // 55000000, what 2.0 answers for an unknown or 3.0 voice, points at the voice (0.8.0).
    server.onMessage = { _, _ in
        var f = Data([0x11, 0xF0, 0x10, 0x00]); f.append(contentsOf: withUnsafeBytes(of: UInt32(55_000_000).bigEndian, Array.init))
        f.append(contentsOf: [0, 0, 0, 2, 0x7B, 0x7D]); return [f]
    }
    do { try await engine.synthesize("x") { _ in }; check(false, "55000000 throws") } catch {
        let text = (error as? SpeechError)?.description ?? ""
        check(text.hasPrefix("code 55000000. The voice ID may not be one Doubao (legacy) can use"), "55000000 explained: \(text)")
    }
    check(DoubaoEngine.handshakeError(status: 401).description == "server error HTTP 401: check the Doubao API key"
          && DoubaoEngine.handshakeError(status: 403).description.contains("resource ID"), "2.0 handshake statuses explained")

    // Session finishes without audio → noAudio.
    server.onMessage = { data, _ in
        guard let f = try? Volc.decode(data) else { return [] }
        switch f.event {
        case Volc.Event.startConnection: return [serverFrame(Volc.Event.connectionStarted)]
        case Volc.Event.startSession: return [serverFrame(Volc.Event.sessionStarted, session: f.sessionID)]
        case Volc.Event.finishSession: return [serverFrame(Volc.Event.sessionFinished, session: f.sessionID)]
        default: return []
        }
    }
    do { try await engine.synthesize("x") { _ in }; check(false, "no audio throws") } catch {
        check((error as? SpeechError)?.description == "no audio returned", "no audio reported")
    }

    // Cancellation while the server stays silent ends promptly with CancellationError.
    server.onMessage = { _, _ in [] }
    let task = Task { try await engine.synthesize("x") { _ in } }
    try? await Task.sleep(nanoseconds: 200_000_000)
    let began = Date()
    task.cancel()
    let result = await task.result
    if case .failure(let e) = result { check(e is CancellationError, "cancel → CancellationError (\(e))") }
    else { check(false, "cancel → failure") }
    check(Date().timeIntervalSince(began) < 1, "cancel is prompt")

    // Nothing listening → transport error without the URL.
    server.stop()
    let dead = DoubaoEngine(endpoint: URL(string: "ws://127.0.0.1:1/x")!, apiKey: "k", resourceID: "r", voice: "v")
    do { try await dead.synthesize("x") { _ in }; check(false, "dead server throws") } catch {
        let e = error as? SpeechError
        check(e?.description.hasPrefix("connection failed") == true && !(e?.description.contains("127.0.0.1") ?? true),
              "transport error, no URL: \(error)")
    }
}

func testReleaseNotes() {
    section("Release notes (0.8.0)")
    func release(_ tag: String, _ body: String, draft: Bool = false, pre: Bool = false) -> [String: Any] {
        ["tag_name": tag, "body": body, "draft": draft, "prerelease": pre, "published_at": "2026-12-19T10:00:00Z"]
    }
    let list: [[String: Any]] = [release("v0.7.0", "old"), release("v0.9.0", "draft", draft: true),
                                 release("v0.8.1-beta", "beta"), release("v0.8.0", "### What's New\r\n\r\n- new"),
                                 release("v0.6.0", "older"), release("v0.5.0", "oldest"), release("v0.8.5", "pre", pre: true)]
    let parsed = ReleaseNotes.parse(try! JSONSerialization.data(withJSONObject: list)) ?? []
    check(parsed.map(\.version) == ["0.8.0", "0.7.0", "0.6.0"], "published, plain versions, newest first, 3 at most: \(parsed.map(\.version))")
    check(parsed.first?.notes == "### What's New\n\n- new" && parsed.first?.date != nil, "notes and date kept, CRLF normalised")
    check(ReleaseNotes.parse(Data("{}".utf8)) == nil && ReleaseNotes.parse(Data("x".utf8)) == nil, "unreadable answers refused")
    check(ReleaseNotes.parse(Data(repeating: 32, count: ReleaseNotes.maxResponseBytes + 1)) == nil, "oversized answer refused")
    let long = ReleaseNotes.parse(try! JSONSerialization.data(withJSONObject: [release("v1.0", String(repeating: "a", count: 30_000))]))
    check(long?.first?.notes.count == ReleaseNotes.maxNoteCharacters, "long notes cut")
    check(ReleaseNotes.url(environment: [:]).absoluteString.hasPrefix("https://api.github.com/repos/frank1ebaby/SonicBoom/releases")
          && ReleaseNotes.url(environment: ["SONIC_BOOM_NOTES_URL": "file:///x"]).scheme == "https",
          "the notes URL can't be redirected without the test switch")

    let md = """
    ### What's New

    - [x] One **bold** thing
      that wraps
    * Two

    A paragraph
    on two lines.
    ## Fixes
    - [ ] Three
    """
    check(ReleaseNotes.blocks(md) == [.heading("What's New"), .bullet("One **bold** thing that wraps"), .bullet("Two"),
                                      .paragraph("A paragraph on two lines."), .heading("Fixes"), .bullet("Three")],
          "headings, bullets (checkboxes dropped, wrapped lines joined) and paragraphs")
    let styled = ReleaseNotes.inline("See [GitHub](https://github.com/frank1ebaby/SonicBoom) or [this](https://evil.example/x) and [a file](skills/boom)")
    let links = styled.runs.compactMap(\.link)
    check(String(styled.characters) == "See GitHub or this and a file"
          && links == [URL(string: "https://github.com/frank1ebaby/SonicBoom")!], "only https github.com links kept")
}

func testDoubao3Engine() async {
    section("Doubao (3.0) engine against a mock server")
    guard let server = try? MockServer() else { check(false, "mock server starts"); return }
    defer { server.stop() }
    func audio(_ bytes: [UInt8]) -> String { #"{"event":"audio","audio":""# + Data(bytes).base64EncodedString() + #""}"# }
    let closed = #"{"event":"final","is_final":true,"reason":"TTS_STREAM_FINAL_REASON_CLOSED"}"#
    server.onMessage = { data, isText in
        guard isText else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        if text.contains(#""event":"init""#) { return [#"{"event":"ready","session_id":"s1"}"#] }
        if text.contains(#""event":"close""#) {
            return [audio([1, 2, 3, 4]), #"{"event":"alignment","text":"x","words":[]}"#, audio([5, 6]), closed]
        }
        return []
    }
    let base = URL(string: "ws://127.0.0.1:\(server.port)/api/v3/text-to-speech")!
    let engine = Doubao3Engine(endpoint: base, apiKey: "SECRET", voice: "my voice/v3")
    let got = Recorder()
    do {
        try await engine.synthesize("Hello [laughs] there") { got.add("\($0.count)") }
        check(got.all == ["4", "2"], "base64 PCM decoded in order, alignment ignored")
    } catch { check(false, "synthesize succeeds: \(error)") }
    let sent = server.received.all
    check(sent.count == 3, "init, text, close (\(sent.count))")
    let initEvent = sent.first.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    let format = initEvent?["output_format"] as? [String: Any]
    check(initEvent?["event"] as? String == "init" && initEvent?["model_id"] as? String == "doubao-seed-tts-3.0"
          && format?["format"] as? String == "pcm" && format?["sample_rate"] as? Int == 24000
          && initEvent?["enable_inline_tag"] as? Bool == false, "init: model, 24 kHz PCM, inline tags off")
    check(sent.count > 1 && sent[1] == Doubao3Engine.textMessage("Hello [laughs] there") && sent.last == #"{"event":"close"}"#,
          "the text as one text event, then close")
    check(server.headers.all.contains("x-api-key=SECRET"), "X-Api-Key header")
    check(engine.url().path(percentEncoded: true) == "/api/v3/text-to-speech/my%20voice%2Fv3/streaming-input",
          "voice encoded as one path segment")
    check(!engine.url().absoluteString.contains("SECRET"), "key not in the URL")

    // A 2.0 voice: the refusal says what to do.
    server.onMessage = { data, isText in
        guard isText, String(decoding: data, as: UTF8.self).contains(#""event":"init""#) else { return [] }
        return [#"{"event":"error","error":{"type":"not_found","code":"voice_not_found","message":"echo SECRET","param":"voice_id","request_id":"r"}}"#]
    }
    do { try await engine.synthesize("x") { _ in }; check(false, "voice error throws") } catch {
        let text = (error as? SpeechError)?.description ?? ""
        check(text.hasPrefix("voice_not_found. Doubao only supports 3.0 voices") && text.contains("Doubao (legacy)")
              && !text.contains("SECRET"), "voice refusal explained, message not echoed: \(text)")
    }
    // Other errors: the code only; unknown codes stay "unknown".
    for (code, expected) in [("insufficient_credits", "server error insufficient_credits"), ("made_up", "server error unknown"),
                             ("forbidden", "forbidden. " + Doubao3Engine.voiceHint)] {
        server.onMessage = { data, isText in
            guard isText, String(decoding: data, as: UTF8.self).contains(#""event":"init""#) else { return [] }
            return [#"{"event":"error","error":{"type":"x","code":""# + code + #"","message":"secret text"}}"#]
        }
        do { try await engine.synthesize("x") { _ in }; check(false, "\(code) throws") } catch {
            check((error as? SpeechError)?.description == expected, "\(code) → \(expected): \(error)")
        }
    }
    // Closed with no audio.
    server.onMessage = { data, isText in
        guard isText else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        if text.contains(#""event":"init""#) { return [#"{"event":"ready"}"#] }
        return text.contains(#""event":"close""#) ? [closed] : []
    }
    do { try await engine.synthesize("x") { _ in }; check(false, "no audio throws") } catch {
        check((error as? SpeechError)?.description == "no audio returned", "no audio: \(error)")
    }
    // A broken audio chunk.
    server.onMessage = { data, isText in
        guard isText else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        if text.contains(#""event":"init""#) { return [#"{"event":"ready"}"#] }
        return text.contains(#""event":"close""#) ? [#"{"event":"audio","audio":"%%%"}"#] : []
    }
    do { try await engine.synthesize("x") { _ in }; check(false, "bad audio throws") } catch {
        check((error as? SpeechError)?.description == "protocol error: bad audio chunk", "bad audio chunk: \(error)")
    }
    // Cancelling while the server keeps quiet ends promptly.
    server.onMessage = { _, _ in [] }
    let started = Date()
    let task = Task { try await engine.synthesize("x") { _ in } }
    try? await Task.sleep(nanoseconds: 200_000_000)
    task.cancel()
    _ = await task.result
    check(Date().timeIntervalSince(started) < 3, "cancel ends it promptly")
    // A refused handshake says why (the server answers HTTP instead of opening the socket).
    check(Doubao3Engine.handshakeError(status: 403).description.contains("enable it in the Volcengine console")
          && Doubao3Engine.handshakeError(status: 401).description.contains("API key")
          && Doubao3Engine.handshakeError(status: 404).description.contains("Doubao (legacy)")
          && Doubao3Engine.handshakeError(status: 500).description == "server error HTTP 500", "handshake statuses explained")
    // An empty voice is refused before connecting.
    let blank = Doubao3Engine(endpoint: base, apiKey: "k", voice: "")
    do { try await blank.synthesize("x") { _ in }; check(false, "blank voice throws") } catch {
        check((error as? SpeechError)?.description == "invalid voice ID", "blank voice refused")
    }
}

func testElevenLabsEngine() async {
    section("ElevenLabs engine against a mock server")
    guard let server = try? MockServer() else { check(false, "mock server starts"); return }
    defer { server.stop() }
    func audio(_ bytes: [UInt8]) -> String { #"{"audio":""# + Data(bytes).base64EncodedString() + #"","normalizedAlignment":{"chars":["x"]}}"# }
    server.onMessage = { data, isText in
        guard isText else { return [] }
        return String(decoding: data, as: UTF8.self) == #"{"text":""}"# ? [audio([1, 2, 3, 4]), audio([5, 6]), #"{"audio":null,"isFinal":true}"#] : []
    }
    let base = URL(string: "ws://127.0.0.1:\(server.port)/v1/text-to-speech")!
    let engine = ElevenLabsEngine(endpoint: base, apiKey: "SECRET", voice: "my voice/x", model: .multilingual)
    let got = Recorder()
    do {
        try await engine.synthesize("Hello there") { got.add("\($0.count)") }
        check(got.all == ["4", "2"], "base64 PCM decoded in order, final ends it")
    } catch { check(false, "synthesize succeeds: \(error)") }
    let sent = server.received.all
    check(sent == [#"{"text":" "}"#, #"{"flush":true,"text":"Hello there "}"#, #"{"text":""}"#],
          "open with a space, the text (ending in a space) flushed, then an empty text: \(sent)")
    check(server.headers.all.contains("xi-api-key=SECRET"), "xi-api-key header")
    let url = engine.url()
    check(url.path(percentEncoded: true) == "/v1/text-to-speech/my%20voice%2Fx/stream-input"
          && url.query == "model_id=eleven_multilingual_v2&output_format=pcm_24000", "voice as one segment; model and format in the query")
    check(!url.absoluteString.contains("SECRET"), "key not in the URL")

    // Errors: recognised kinds only, never the server's text.
    for (body, expected) in [
        (#"{"message":"Invalid API key SECRET","error":"invalid_api_key","code":1008}"#, "server error check the ElevenLabs API key"),
        (#"{"message":"This request exceeds your quota","error":"quota_exceeded"}"#, "server error ElevenLabs quota used up for this month"),
        (#"{"message":"A voice with voice_id x was not found","error":"voice_not_found"}"#, "voice not available. " + ElevenLabsEngine.voiceHint),
        (#"{"message":"something SECRET went wrong"}"#, "server error ElevenLabs refused the request"),
    ] {
        server.onMessage = { data, isText in
            guard isText, String(decoding: data, as: UTF8.self) == #"{"text":" "}"# else { return [] }
            return [body]
        }
        do { try await engine.synthesize("x") { _ in }; check(false, "error throws") } catch {
            let text = (error as? SpeechError)?.description ?? ""
            check(text == expected && !text.contains("SECRET"), "\(expected): \(text)")
        }
    }
    check(ElevenLabsEngine.classify("Model eleven_v3 is not supported")?.description.contains("model") == true
          && ElevenLabsEngine.classify("Unusual activity") == nil, "classify")
    check(ElevenLabsEngine.handshakeError(status: 401).description == "server error HTTP 401: check the ElevenLabs API key"
          && ElevenLabsEngine.handshakeError(status: 404).description.hasPrefix("HTTP 404. Check the voice ID"), "handshake statuses")
    // Final with no audio.
    server.onMessage = { data, isText in
        guard isText, String(decoding: data, as: UTF8.self) == #"{"text":""}"# else { return [] }
        return [#"{"isFinal":true}"#]
    }
    do { try await engine.synthesize("x") { _ in }; check(false, "no audio throws") } catch {
        check((error as? SpeechError)?.description == "no audio returned", "no audio: \(error)")
    }
    // Cancelling while the server keeps quiet ends promptly.
    server.onMessage = { _, _ in [] }
    let started = Date()
    let task = Task { try await engine.synthesize("x") { _ in } }
    try? await Task.sleep(nanoseconds: 200_000_000)
    task.cancel()
    _ = await task.result
    check(Date().timeIntervalSince(started) < 3, "cancel ends it promptly")
    let blank = ElevenLabsEngine(endpoint: base, apiKey: "k", voice: "")
    do { try await blank.synthesize("x") { _ in }; check(false, "blank voice throws") } catch {
        check((error as? SpeechError)?.description == "invalid voice ID", "blank voice refused")
    }

    // Voice lookup: request and answer.
    let lookup = ElevenLabsVoices.request("ab/c d", apiKey: "SECRET")
    check(lookup.url?.absoluteString == "https://api.elevenlabs.io/v1/voices/ab%2Fc%20d"
          && lookup.value(forHTTPHeaderField: "xi-api-key") == "SECRET" && lookup.httpMethod == "GET", "lookup request")
    check(ElevenLabsVoices.name(from: Data(#"{"voice_id":"x","name":"  Bella  ","category":"premade"}"#.utf8)) == "Bella"
          && ElevenLabsVoices.name(from: Data(#"{"name":""}"#.utf8)) == nil
          && ElevenLabsVoices.name(from: Data("not json".utf8)) == nil
          && ElevenLabsVoices.name(from: Data(("{\"name\":\"" + String(repeating: "a", count: 99) + "\"}").utf8))?.count == VoiceNames.maxLength,
          "lookup answer: name trimmed and capped")
    // 0.9.1: a key without Voices: Read is told apart from a bad key; neither blames speaking.
    check(ElevenLabsVoices.result(status: 401, data: Data(#"{"detail":{"status":"missing_permissions","message":"The API key you used is missing the permission voices_read"}}"#.utf8)) == .failure(.noVoicesPermission)
          && ElevenLabsVoices.result(status: 401, data: Data(#"{"detail":{"status":"invalid_api_key"}}"#.utf8)) == .failure(.badKey)
          && ElevenLabsVoices.result(status: 404, data: Data()) == .failure(.notFound)
          && ElevenLabsVoices.result(status: 200, data: Data(#"{"name":"Bella"}"#.utf8)) == .success("Bella")
          && ElevenLabsVoices.result(status: 500, data: Data()) == .failure(.failed("HTTP 500")), "lookup statuses")
    check(ElevenLabsVoices.LookupError.noVoicesPermission.message.contains("Voices: Read")
          && ElevenLabsVoices.LookupError.badKey.message.contains("Voices: Read"), "lookup refusals mention Voices: Read")
}

func testVoiceNames() {
    section("Voice names (0.9.0)")
    let named = ["hpp4J3VqNfWAUOO0d1Us": "Bella", "abc": "Sarah"]
    check(VoiceNames.resolve("Bella", named: named) == "hpp4J3VqNfWAUOO0d1Us" && VoiceNames.resolve(" sarah ", named: named) == "abc",
          "a name resolves to its ID, ignoring case and spaces")
    check(VoiceNames.resolve("abc", named: named) == "abc" && VoiceNames.resolve("zzz", named: named) == "zzz", "an ID stays an ID")
    check(VoiceNames.resolve("Twin", named: ["a": "Twin", "b": "twin"]) == "Twin", "an ambiguous name isn't guessed")
    check(VoiceNames.cleaned("  Line\nbreak  ") == "Line break" && VoiceNames.cleaned("   ") == nil
          && VoiceNames.cleaned(String(repeating: "x", count: 60))?.count == VoiceNames.maxLength, "names cleaned")
    let cleaned = VoiceNames.cleaned(["elevenlabs": ["a": "A", "gone": "G", "b": " "], "nope": ["x": "X"]],
                                     saved: ["elevenlabs": ["a", "b"]])
    check(cleaned == ["elevenlabs": ["a": "A"]], "names kept only for saved voices of known engines: \(cleaned)")
    // settings.json: a 0.8.0 file loads; names and the model round-trip.
    let old = try? JSONDecoder().decode(Settings.self, from: Data(#"{"engine":"doubao","savedVoices":{"cloud":["x"]}}"#.utf8))
    check(old?.voiceNames == [:] && old?.elevenLabsModel == "eleven_flash_v2_5", "a 0.8.0 settings file loads")
    var settings = Settings()
    settings.voiceNames = ["cloud": ["x": "Dacey"]]
    settings.elevenLabsModel = "eleven_multilingual_v2"
    let again = (try? JSONEncoder().encode(settings)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
    check(again?.voiceNames == ["cloud": ["x": "Dacey"]] && again?.elevenLabsModel == "eleven_multilingual_v2", "names and model saved")
    // 0.10.1 (R3-02): which ElevenLabs voices are known to work outlives a restart.
    settings.checkedVoices = ["abc"]
    let checked = (try? JSONEncoder().encode(settings)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
    check(checked?.checkedVoices == ["abc"] && old?.checkedVoices == [], "checked voices saved; none in an older file")
}

func testKeyTests() {
    section("Test results in Settings (0.10.1)")
    var tests = KeyTests()
    let old = UUID(), new = UUID(), other = UUID()
    tests.start(.elevenlabs, id: old, name: "Multilingual v2")
    tests.start(.deepseek, id: other, name: "DeepSeek")
    tests.start(.elevenlabs, id: new, name: "Flash v2.5")
    check(tests.finish(old) == nil, "an older test can't overwrite a newer one")
    let done = tests.finish(new)
    check(done?.engine == .elevenlabs && done?.name == "Flash v2.5" && tests.finish(new) == nil, "the latest reports once, under its own name")
    check(tests.finish(other)?.engine == .deepseek, "each engine has its own")
    tests.start(.elevenlabs, id: old, name: "Multilingual v2")
    tests.forget(.elevenlabs)
    check(tests.finish(old) == nil, "a result from before a model switch isn't shown")
    check(tests.finish(UUID()) == nil, "ordinary messages aren't tests")
}

func testDeepSeekEngine() async {
    section("DeepSeek engine against a mock server")
    guard let server = try? MockServer() else { check(false, "mock server starts"); return }
    defer { server.stop() }
    server.onMessage = { data, isText in
        guard isText, String(decoding: data, as: UTF8.self).contains("finish_text") else { return [] }
        return [Data([1, 2, 3, 4]), Data([5, 6]), #"{"event":"finish","code":"success"}"#]
    }
    let base = URL(string: "ws://127.0.0.1:\(server.port)/v1/tools/tts")!
    let engine = DeepSeekEngine(endpoint: base, apiKey: "SECRET", voice: "tide")
    let audio = Recorder()
    let long = String(repeating: "a", count: 170)
    do {
        try await engine.synthesize(long) { audio.add("\($0.count)") }
        check(audio.all == ["4", "2"], "PCM delivered")
    } catch { check(false, "synthesize succeeds: \(error)") }
    let texts = server.received.all
    check(texts.count == 4 && texts.last == #"{"event":"finish_text"}"#, "3 text chunks + finish_text (\(texts.count))")
    check(server.headers.all.contains("authorization=Bearer SECRET"), "bearer header")
    let url = engine.makeRequest().url!.absoluteString
    check(url.contains("voice_id=tide") && url.contains("format=pcm") && !url.contains("SECRET"), "query has voice, not key")

    server.onMessage = { data, isText in
        isText && String(decoding: data, as: UTF8.self).contains("finish_text")
            ? [#"{"event":"finish","code":"content_filter","message":"secret text"}"#] : []
    }
    do { try await engine.synthesize("x") { _ in }; check(false, "error code throws") } catch {
        let e = error as? SpeechError
        check(e?.description == "server error content_filter", "finish code reported: \(error)")
    }
}

@MainActor
func makeController(_ engine: FakeEngine, sink: SilentSink = SilentSink(), says: Recorder,
                    log: SpeechLog) -> (SpeechController, Recorder) {
    let controller = SpeechController(log: log)
    let statuses = Recorder()
    controller.makeSink = { sink }
    controller.makeEngine = { _, _, _ in engine }
    controller.runSay = { text, voice in says.add("\(voice)|\(text)") }
    controller.onStatus = { _, status in statuses.add(status.label) }
    return (controller, statuses)
}

@MainActor
func testController() async {
    section("Speech controller")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("boom-tests-\(UUID().uuidString)")
    let log = SpeechLog(url: dir.appendingPathComponent("speech.log"))
    let says = Recorder()

    // Plain success.
    var engine = FakeEngine([.audio(6)])
    var sink = SilentSink()
    var (c, statuses) = makeController(engine, sink: sink, says: says, log: log)
    check(c.speak("**Hello** there", engine: .cloud, voice: "") != .empty, "accepted")
    await c.waitForCurrent()
    check(engine.texts == ["Hello there"], "cleaned text sent")
    check(sink.bytes.count == 6 && sink.stopped, "audio reached the sink, sink closed")
    check(statuses.all == ["speaking…", "spoken"], "statuses \(statuses.all)")
    check(c.speak(" ``` ``` ", engine: .cloud, voice: "") == .empty, "empty after cleaning")

    // Barge-in: second message interrupts the first.
    engine = FakeEngine([.hang, .audio(2)])
    sink = SilentSink()
    (c, statuses) = makeController(engine, sink: sink, says: says, log: log)
    c.speak("first", engine: .cloud, voice: "")
    try? await Task.sleep(nanoseconds: 50_000_000)
    c.speak("second", engine: .cloud, voice: "")
    await c.waitForCurrent()
    try? await Task.sleep(nanoseconds: 50_000_000)
    check(statuses.all.contains("interrupted") && statuses.all.last == "spoken", "first interrupted, second spoken \(statuses.all)")
    check(says.all.isEmpty, "interruption is not a failure (no say)")

    // Error before audio: straight to say, no retry.
    engine = FakeEngine([.fail(.transport("x")), .audio(4)])
    (c, statuses) = makeController(engine, says: says, log: log)
    c.speak("fail fast", engine: .cloud, voice: "v1")
    await c.waitForCurrent()
    check(engine.texts.count == 1, "no retry")
    check(says.all.last == "|fail fast", "fell back to say with the system voice \(says.all)")
    // 0.9.1 (R2-01): the fallback uses the voice the app picks for the text.
    engine = FakeEngine([.fail(.transport("x"))])
    (c, statuses) = makeController(engine, says: says, log: log)
    c.fallbackVoice = { text in text.contains("这") ? "Tingting" : "Daniel" }
    c.speak("这是本机语音。", engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(says.all.last == "Tingting|这是本机语音。", "fallback speaks with the chosen voice \(says.all)")
    check(statuses.all.last == "spoken (macOS built-in voice)", "status fellBack")

    engine = FakeEngine([.fail(.server("content_filter"))])
    (c, statuses) = makeController(engine, says: says, log: log)
    c.speak("deepseek down", engine: .deepseek, voice: "")
    await c.waitForCurrent()
    check(engine.texts.count == 1 && says.all.last == "|deepseek down", "DeepSeek error → say")

    // No audio at all within the limit → say takes over promptly.
    engine = FakeEngine([.hang])
    (c, statuses) = makeController(engine, says: says, log: log)
    c.audioTimeout = 0.3
    var began = Date()
    c.speak("silent cloud", engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(says.all.last == "|silent cloud" && statuses.all.last == "spoken (macOS built-in voice)", "first-audio timeout → say")
    check(Date().timeIntervalSince(began) < 1.0, "took over within the limit (\(Date().timeIntervalSince(began)))")

    // Audio stops mid-message → cloud audio cut, whole message spoken by say.
    engine = FakeEngine([.audioThenHang])
    sink = SilentSink()
    (c, statuses) = makeController(engine, sink: sink, says: says, log: log)
    c.audioTimeout = 0.3
    c.speak("stalls halfway", engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(sink.stopped && says.all.last == "|stalls halfway", "mid-message stall → whole message via say")

    // Too much audio → cut off, whole message via say; exactly the limit is fine.
    check(SpeechController.defaultMaxAudioBytes == 28_800_000, "audio cap: 10 minutes of 24 kHz 16-bit")
    check(SpeechError.tooMuchAudio(28_800_000).description == "too much audio (over 28 MB)", "audio cap message")
    engine = FakeEngine([.drip(chunks: 50, every: 5_000_000)])
    sink = SilentSink()
    (c, statuses) = makeController(engine, sink: sink, says: says, log: log)
    c.maxAudioBytes = 8
    began = Date()
    c.speak("endless audio", engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(sink.bytes.count <= 8 && sink.stopped, "audio past the cap never reaches the player (\(sink.bytes.count) bytes)")
    check(says.all.last == "|endless audio" && statuses.all.last == "spoken (macOS built-in voice)", "too much audio → say")
    check(Date().timeIntervalSince(began) < 0.5, "engine cut off promptly (\(Date().timeIntervalSince(began)))")
    engine = FakeEngine([.audio(8)])
    sink = SilentSink()
    (c, statuses) = makeController(engine, sink: sink, says: says, log: log)
    c.maxAudioBytes = 8
    c.speak("just fits", engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(sink.bytes.count == 8 && statuses.all.last == "spoken", "audio exactly at the cap is spoken")

    // Steady chunks slower than the limit in total, but never 0.3 s apart → no fallback.
    engine = FakeEngine([.drip(chunks: 6, every: 150_000_000)])
    (c, statuses) = makeController(engine, says: says, log: log)
    c.audioTimeout = 0.3
    let saysBeforeDrip = says.all.count
    began = Date()
    c.speak("slow but steady", engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(says.all.count == saysBeforeDrip && statuses.all.last == "spoken"
          && Date().timeIntervalSince(began) > 0.8, "steady audio is never cut off")

    // Missing credentials: engine can't be built → say.
    (c, statuses) = makeController(engine, says: says, log: log)
    c.makeEngine = EngineFactory.make
    c.environment = [:]
    c.speak("no keys", engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(says.all.last == "|no keys" && statuses.all.last == "spoken (macOS built-in voice)", "missing keys → say")

    // Error after audio started → cloud audio cut, whole message spoken by say.
    engine = FakeEngine([.audioThenFail(.transport("x"))])
    sink = SilentSink()
    (c, statuses) = makeController(engine, sink: sink, says: says, log: log)
    c.speak("half", engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(sink.stopped && says.all.last == "|half" && statuses.all.last == "spoken (macOS built-in voice)",
          "mid-audio error → whole message via say")

    // Interrupted while a cloud engine is quiet: never a fallback, even past the limit.
    engine = FakeEngine([.hang, .audio(2)])
    (c, statuses) = makeController(engine, says: says, log: log)
    c.audioTimeout = 0.3
    let saysBeforeStop = says.all.count
    c.speak("quiet", engine: .cloud, voice: "")
    try? await Task.sleep(nanoseconds: 100_000_000)
    c.stop()
    try? await Task.sleep(nanoseconds: 500_000_000)
    check(says.all.count == saysBeforeStop && statuses.all.last == "interrupted", "Stop isn't a failure (\(statuses.all))")

    // say engine uses the voice id.
    (c, statuses) = makeController(engine, says: says, log: log)
    c.speak("mac voice", engine: .say, voice: "Samantha")
    await c.waitForCurrent()
    check(says.all.last == "Samantha|mac voice", "say engine with voice")

    // Too long → notice.
    engine = FakeEngine([.audio(2)])
    (c, statuses) = makeController(engine, says: says, log: log)
    c.speak(String(repeating: "word ", count: 300), engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(engine.texts == [SpeechController.tooLongNotice], "long text replaced by notice")

    // Settings ▸ General (0.12.1): a longer limit, and no macOS voice after a cloud failure.
    engine = FakeEngine(Array(repeating: .audio(2), count: 4))
    (c, statuses) = makeController(engine, says: says, log: log)
    for (limit, count) in [(3000, 3000), (3000, 3001), (400, 400), (400, 401)] {
        c.maxCharacters = limit
        c.speak(String(repeating: "a", count: count), engine: .cloud, voice: "")
        await c.waitForCurrent()
    }
    check(engine.texts.map(\.count) == [3000, 39, 400, 39], "the chosen length is the limit (\(engine.texts.map(\.count)))")
    check(SpeechController.audioCap(400) == 28_800_000 && SpeechController.audioCap(3000) == 108_000_000, "longer messages may bring more audio")
    c.maxCharacters = 1500
    check(c.maxAudioBytes == SpeechController.audioCap(1500) && SpeechController.audioCap(40_000) == 172_800_000, "the cap follows the setting, up to an hour")
    engine = FakeEngine([.fail(.transport("x")), .audioThenFail(.transport("x")), .hang])
    sink = SilentSink()
    (c, statuses) = makeController(engine, sink: sink, says: says, log: log)
    c.cloudFallback = false
    c.audioTimeout = 0.3
    let saysBeforeOff = says.all.count
    for text in ["fails", "fails halfway", "goes quiet"] {
        c.speak(text, engine: .cloud, voice: "")
        await c.waitForCurrent()
        check(statuses.all.last == LineStatus.failed("").label && (sink.stopped || sink.bytes.isEmpty), "no fallback: \(text) → \(statuses.all.last ?? "-")")
    }
    c.makeEngine = EngineFactory.make
    c.environment = [:]
    c.speak("no key", engine: .cloud, voice: "")
    await c.waitForCurrent()
    check(statuses.all.last == LineStatus.failed("").label && says.all.count == saysBeforeOff, "nor without a key; the macOS voice stays quiet")
    c.speak("mac", engine: .say, voice: "")
    await c.waitForCurrent()
    check(says.all.last == "|mac", "the macOS voice itself still speaks")

    // Mute: refuses, stops current, persists.
    engine = FakeEngine([.hang])
    sink = SilentSink()
    (c, statuses) = makeController(engine, sink: sink, says: says, log: log)
    c.speak("playing", engine: .cloud, voice: "")
    try? await Task.sleep(nanoseconds: 50_000_000)
    c.setMuted(true)
    try? await Task.sleep(nanoseconds: 100_000_000)
    check(statuses.all.last == "interrupted", "mute stops current line")
    check(c.speak("hello", engine: .cloud, voice: "") == .muted, "muted refuses")
    check(c.muted, "mute state kept")
    c.setMuted(false)

    // Log: timings only, never the text, private file.
    log.flush()
    let text = (try? String(contentsOf: log.url, encoding: .utf8)) ?? ""
    check(text.contains("engine=cloud") && text.contains("first_audio=") && text.contains("result=spoken"), "log has fields")
    check(text.contains("result=spoken_(macOS_say)") && text.range(of: #"fallback_at=0\.\d\ds"#, options: .regularExpression) != nil,
          "log records when say took over")
    check(!text.contains("Hello") && !text.contains("retry me") && !text.contains("mac voice") && !text.contains("playing"),
          "log has no spoken text")
    let perms = (try? FileManager.default.attributesOfItem(atPath: log.url.path)[.posixPermissions] as? Int) ?? 0
    check(perms == 0o600, "log is 0600 (\(String(perms, radix: 8)))")
    try? FileManager.default.removeItem(at: dir)
}

/// Several agents speak at once; a new message cuts off only its own speaker's older one (0.10.0).
@MainActor
func testSpeakTogether() async {
    section("Speaking together")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("boom-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = SpeechLog(url: dir.appendingPathComponent("speech.log"))
    let says = Recorder()
    final class Statuses { var all: [UUID: LineStatus] = [:] }
    func make() -> (SpeechController, Statuses) {
        let c = makeController(FakeEngine(Array(repeating: .audioThenHang, count: 40)), says: says, log: log).0
        c.makeSink = { SilentSink() }
        let statuses = Statuses()
        c.onStatus = { statuses.all[$0] = $1 }
        return (c, statuses)
    }
    func id(_ reply: SpeakReply) -> UUID { if case .accepted(let id) = reply { return id }; return UUID() }
    func settle() async { try? await Task.sleep(nanoseconds: 80_000_000) }

    var (c, statuses) = make()
    let a1 = id(c.speak("a1", engine: .cloud, voice: "", speaker: "A"))
    let b1 = id(c.speak("b1", engine: .deepseek, voice: "", speaker: "B"))
    let w1 = id(c.speak("w1", engine: .cloud, voice: ""))
    await settle()
    check([a1, b1, w1].allSatisfy { statuses.all[$0] == .speaking }, "A, B and the window speak at the same time")
    let a2 = id(c.speak("a2", engine: .cloud, voice: "", speaker: "A"))
    await settle()
    check(statuses.all[a1] == .interrupted && statuses.all[a2] == .speaking, "A's new message cuts off A's older one")
    check(statuses.all[b1] == .speaking && statuses.all[w1] == .speaking, "B and the window keep speaking")
    c.stop()
    await settle()
    check([a2, b1, w1].allSatisfy { statuses.all[$0] == .interrupted } && says.all.isEmpty, "Stop stops everyone, with no fallback")

    // At most 10; a speaker already among them can still replace its own message.
    (c, statuses) = make()
    check(c.maxTogether == 10, "ten at most")
    let ids = (0..<10).map { id(c.speak("m", engine: .cloud, voice: "", speaker: "agent \($0)")) }
    check(c.speak("one too many", engine: .cloud, voice: "", speaker: "agent 10") == .busy, "the 11th speaker is refused")
    let again = id(c.speak("newer", engine: .cloud, voice: "", speaker: "agent 3"))
    await settle()
    check(ids.enumerated().allSatisfy { statuses.all[$1] == ($0 == 3 ? .interrupted : .speaking) } && statuses.all[again] == .speaking,
          "nobody else is disturbed")
    c.setMuted(true)
    await settle()
    check(statuses.all.values.allSatisfy { $0 == .interrupted }, "Mute stops everyone")
    c.setMuted(false)

    // Fewer, if chosen in Settings (0.12.1). Lowering it cuts nobody off.
    (c, statuses) = make()
    c.maxTogether = 2
    let two = ["A", "B"].map { id(c.speak("m", engine: .cloud, voice: "", speaker: $0)) }
    check(c.speak("m", engine: .cloud, voice: "", speaker: "C") == .busy, "the 3rd of 2 is refused")
    c.maxTogether = 1
    await settle()
    check(two.allSatisfy { statuses.all[$0] == .speaking }, "lowering the limit cuts nobody off")
    check(c.speak("newer", engine: .cloud, voice: "", speaker: "A") != .busy, "and A can still replace its own")
    c.stop()
    await settle()
    check(c.speak("m", engine: .cloud, voice: "", speaker: "A") != .busy
          && c.speak("m", engine: .cloud, voice: "", speaker: "B") == .busy, "one at a time")
    c.stop()
    check(SpeakingLimits.full(1) == "Someone else is already speaking" && SpeakingLimits.full(3) == "3 others are already speaking", "and the refusal counts right")

    // A finished message frees its place.
    let quick = makeController(FakeEngine([]), says: says, log: log).0
    for i in 0..<10 { quick.speak("m", engine: .cloud, voice: "", speaker: "s\(i)") }
    await quick.waitForCurrent()
    check(quick.speak("next", engine: .cloud, voice: "", speaker: "s10") != .busy, "finished messages free their places")
    await quick.waitForCurrent()

    // One speaker's failure is its own: the other isn't cut off.
    let mixed = FakeEngine([.audioThenHang, .fail(.transport("x"))])
    let m = makeController(mixed, says: says, log: log).0
    let mixedStatuses = Statuses()
    m.onStatus = { mixedStatuses.all[$0] = $1 }
    let ok = id(m.speak("fine", engine: .cloud, voice: "", speaker: "A"))
    await settle()
    let bad = id(m.speak("falls back", engine: .cloud, voice: "", speaker: "B"))
    await settle()
    check(mixedStatuses.all[ok] == .speaking && mixedStatuses.all[bad]?.reason != nil && says.all.last == "|falls back",
          "one falls back while the other keeps speaking")
    m.stop()
    await settle()
    log.flush()
    let text = (try? String(contentsOf: log.url, encoding: .utf8)) ?? ""
    check(text.contains("together=3") && text.contains("together=10") && !text.contains("agent 3"), "log counts speakers, without naming them")
}

/// `boom --stop --from <name>` through the real command and socket, with a real controller (0.10.0).
@MainActor
func testStopOneSpeaker(binary: String) async {
    section("Stopping one speaker")
    let dir = URL(fileURLWithPath: "/tmp/booms-\(getpid())")
    try? FileManager.default.removeItem(at: dir)
    defer { try? FileManager.default.removeItem(at: dir) }
    let says = Recorder()
    let c = makeController(FakeEngine(Array(repeating: .audioThenHang, count: 20)), says: says,
                           log: SpeechLog(url: dir.appendingPathComponent("speech.log"))).0
    c.makeSink = { SilentSink() }
    final class Statuses { var byText: [String: LineStatus] = [:]; var texts: [UUID: String] = [:] }
    let statuses = Statuses()
    c.onStatus = { id, status in if let text = statuses.texts[id] { statuses.byText[text] = status } }
    let server = BoomServer(path: dir.appendingPathComponent("boom.sock").path) { request in
        if request.cmd == .stop { c.stop(only: request.speaker) }
        if request.cmd == .speak, let text = request.text,
           case .accepted(let id) = c.speak(text, engine: .cloud, voice: "", speaker: request.speaker ?? "boom") {
            statuses.texts[id] = text
            statuses.byText[text] = .speaking
        }
        return BoomReply(ok: true, result: "accepted")
    }
    do { try server.start() } catch { check(false, "server starts: \(error)"); return }
    defer { server.stop() }
    let env = ["SONIC_BOOM_HOME": dir.path, "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
    func boom(_ args: [String], _ extra: [String: String] = [:]) async -> Int32 {
        let result = await runProcess(binary, ["--cli"] + args, env: env.merging(extra) { $1 })
        try? await Task.sleep(nanoseconds: 60_000_000)
        return result.0
    }
    func speaking(_ text: String) -> Bool { statuses.byText[text] == .speaking }

    _ = await boom(["--from", "Friday", "f1"])
    _ = await boom(["--from", "jarvis", "j1"])
    check(speaking("f1") && speaking("j1"), "two named speakers talk together")
    var code = await boom(["--stop", "--from", "nobody"])
    check(code == 0 && speaking("f1") && speaking("j1"), "a name that isn't speaking: exit 0, nobody stopped")
    code = await boom(["--stop", "--from", " fRIDAY "], ["BOOM_FROM": "jarvis"])
    check(code == 0 && statuses.byText["f1"] == .interrupted && speaking("j1"),
          "one stops and the other keeps talking; case and spaces don't matter")
    _ = await boom(["--from", "Friday", "f2"])
    code = await boom(["--stop", "--from", " "])
    check(code == 2 && speaking("f2") && speaking("j1"), "a blank name is refused and stops nobody")
    code = await boom(["--stop"], ["BOOM_FROM": "friday"])
    check(code == 0 && statuses.byText["f2"] == .interrupted && statuses.byText["j1"] == .interrupted,
          "plain --stop stops everyone, even with BOOM_FROM set")
    check(says.all.isEmpty, "a stop is never a fallback")
}

func testCaller() {
    section("Who is calling boom")
    typealias P = Caller.Process
    func find(_ from: String? = nil, _ env: [String: String] = [:], _ ancestors: [P] = [], folder: String = "/p",
              arguments: [Int32: [String]] = [:]) -> Caller {
        Caller.find(from: from, environment: env, ancestors: ancestors, folder: folder) { arguments[$0] ?? [] }
    }
    let tab1 = [P(pid: 5, name: "zsh", terminal: nil), P(pid: 4, name: "claude", terminal: 11), P(pid: 3, name: "zsh", terminal: 11)]
    let tab2 = [P(pid: 9, name: "bash", terminal: nil), P(pid: 8, name: "claude", terminal: 12)]
    let a = ["CLAUDE_CODE_SESSION_ID": "a"], b = ["CLAUDE_CODE_SESSION_ID": "b"]
    check(find(nil, a, tab1) != find(nil, b, tab1), "two Claude Code sessions differ")
    check(find(nil, a, tab1) == find(nil, a, tab2) && find(nil, a).name == "Claude Code", "one session is one speaker, tool call or hook")
    check(find(nil, ["CODEX_THREAD_ID": "t"]).name == "Codex", "Codex by its thread")
    let both = a.merging(["CODEX_THREAD_ID": "t"]) { $1 }
    check(find(nil, both).key != find(nil, a).key && find(nil, both, [P(pid: 2, name: "codex", terminal: nil)] + tab1).name == "Codex",
          "Codex started by Claude Code is its own speaker")
    // Codex's notify: the thread ID is only in the JSON handed to the calling script.
    let script = [P(pid: 7, name: "bash", terminal: nil)]
    let json = #"{"type":"agent-turn-complete","thread-id":"t","last-assistant-message":"secret reply"}"#
    let notify = find(nil, [:], script, arguments: [7: ["bash", "notify.sh", json]])
    check(notify == find(nil, ["CODEX_THREAD_ID": "t"]), "notify and the same thread's commands are one speaker")
    check(!notify.key.contains("secret") && find(nil, [:], script, arguments: [7: ["{\"thread-id\" broken"]]) == .unknown,
          "only the ID is taken; bad JSON is ignored")
    // No session ID.
    check(find(nil, [:], tab1) != find(nil, [:], tab2), "two terminal tabs differ")
    check(find(nil, [:], tab1) == find(nil, [:], Array(tab1.dropFirst())), "a hook without a terminal belongs to its agent's tab")
    let app = [P(pid: 21, name: "python3.12", terminal: nil), P(pid: 20, name: "codex", terminal: nil)]
    let later = [P(pid: 22, name: "-zsh", terminal: nil), P(pid: 20, name: "codex", terminal: nil)]
    check(find(nil, [:], app) == find(nil, [:], later) && find(nil, [:], app).name == "Codex", "hook scripts are skipped")
    check(find(nil, [:], app) != find(nil, [:], app, folder: "/q"), "one app, two folders: two speakers")
    check(find() == .unknown, "nothing known")
    // By hand.
    check(find(" Jarvis ", a, tab1) == Caller(key: "from:jarvis", name: "Jarvis") && find("jarvis", b).key == "from:jarvis", "--from wins, ignoring case")
    check(find("  ", a) == find(nil, a), "a blank --from is ignored")
    check(find("window").key != Caller.window && find("boom").key != Caller.unknown.key, "a name can't pose as the window")
    // The real process list.
    let count = withUnsafeBytes(of: Int32(2)) { Array($0) }
    check(Caller.parseArguments(count + Array("/bin/x\0\0\0x\0hi\0SECRET=1\0".utf8)) == ["x", "hi"], "arguments parsed, environment left out")
    check(Caller.parseArguments([]) == [] && Caller.parseArguments(count) == [] && Caller.parseArguments(count + [120]) == [], "short data is safe")
    check(Caller.ancestors().first?.pid == getppid(), "finds the calling process")
}

func testCLIParsing() {
    section("CLI options")
    let p = { (args: [String], env: [String: String]) in try? BoomCLI.parse(args, environment: env) }
    check(p(["hello", "world"], [:])?.words == ["hello", "world"], "words")
    check(p(["--tts", "say", "--tone", "Alex", "hi"], [:]).map { $0.engine == "say" && $0.voice == "Alex" } == true, "engine + voice")
    check(p(["--voice", "v"], [:])?.voice == "v", "--voice alias")
    check(p(["--update"], [:])?.update == true, "--update")
    check(p(["update"], [:]).map { !$0.update && $0.words == ["update"] } == true, "boom update (no dashes) is still text to speak")
    check(p(["--update", "now"], [:]) == nil && p(["--update", "--mute"], [:]) == nil && p(["--update", "--dry-run"], [:]) == nil,
          "--update takes no text and no other command")
    check(p([], ["BOOM_TTS": "deepseek", "BOOM_TONE": "tide"]).map { $0.engine == "deepseek" && $0.voice == "tide" } == true, "env defaults")
    check(p(["--tts", "cloud"], ["BOOM_TTS": "say"])?.engine == "cloud", "flag beats env")
    check(p(["--from", "jarvis", "hi"], ["BOOM_FROM": "x"])?.from == "jarvis" && p(["hi"], ["BOOM_FROM": "x"])?.from == "x", "--from, BOOM_FROM")
    check(p(["--from"], [:]) == nil, "--from needs a name")
    check(p(["--stop", "--from", "x"], ["BOOM_FROM": "y"]).map { $0.fromFlag && $0.from == "x" } == true
          && p(["--stop"], ["BOOM_FROM": "y"])?.fromFlag == false, "--stop tells --from from BOOM_FROM")
    check(p(["--stop", "--from", "  "], [:]) == nil, "--stop with a blank --from is a mistake, not everyone")
    check(p(["--mute"], [:])?.command == .mute, "--mute")
    check(p(["--", "--mute"], [:])?.words == ["--mute"], "-- ends options")
    check(p(["--tts", "bogus"], [:]) == nil, "bad engine")
    check(p(["--tts", "local"], [:]) == nil, "local engine is gone")
    check(p(["--tts"], [:]) == nil, "missing value")
    check(p(["--mute", "text"], [:]) == nil, "mute takes no text")
    check(p(["--mute", "--stop"], [:]) == nil, "one command only")
    check(p(["--wat"], [:]) == nil, "unknown option")
}

func runProcess(_ path: String, _ args: [String], env: [String: String], stdin: String? = nil) async -> (Int32, String, String) {
    await Task.detached {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = env
        let out = Pipe(), err = Pipe(), input = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = input
        try? p.run()
        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try? input.fileHandleForWriting.close()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }.value
}

@MainActor
func testSocketAndBinary(binary: String) async {
    section("CLI ↔ app socket")
    let dir = URL(fileURLWithPath: "/tmp/boomt-\(getpid())") // short: socket paths max 104 bytes
    try? FileManager.default.removeItem(at: dir)
    let path = dir.appendingPathComponent("boom.sock").path
    let got = Recorder()
    let callers = Recorder()
    var muted = false
    let server = BoomServer(path: path) { request in
        callers.add("\(request.speaker ?? "-")|\(request.from ?? "-")")
        got.add("\(request.cmd.rawValue)|\(request.text ?? "")|\(request.engine ?? "-")|\(request.voice ?? "-")")
        switch request.cmd {
        case .speak:
            if request.text == "crowded" { return BoomReply(ok: true, result: "busy") }
            if request.text == "needs a voice" { return BoomReply(ok: true, result: "no-voice") }
            return BoomReply(ok: true, result: muted ? "muted" : "accepted")
        case .mute: muted = true; return BoomReply(ok: true, muted: true)
        case .unmute: muted = false; return BoomReply(ok: true, muted: false)
        case .stop: return BoomReply(ok: true)
        case .status: return BoomReply(ok: true, muted: muted, engine: "cloud", voice: "",
                                       keys: ["cloud": "saved", "deepseek": "shell"], speaking: 2, compact: true,
                                       savedVoices: ["deepseek": ["tide", "my_voice"]])
        }
    }
    // A stale socket file from a crash must not block start-up.
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: Data("stale".utf8))
    do { try server.start() } catch { check(false, "server starts: \(error)"); return }
    defer { server.stop() }

    let dirPerms = (try? FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int) ?? 0
    let sockPerms = (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? 0
    check(dirPerms == 0o700 && sockPerms == 0o600, "folder 0700, socket 0600 (\(String(dirPerms, radix: 8)), \(String(sockPerms, radix: 8)))")
    do { try BoomServer(path: path) { _ in BoomReply(ok: true) }.start(); check(false, "second server refused") } catch {
        check("\(error)" == "another Sonic Boom is already listening", "second server refused")
    }

    check(BoomSocket.path(environment: ["SONIC_BOOM_HOME": dir.path]) == path, "SONIC_BOOM_HOME sets the socket path")
    let env = ["SONIC_BOOM_HOME": dir.path, "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
    let boomDir = FileManager.default.temporaryDirectory.appendingPathComponent("boombin-\(getpid())")
    try? FileManager.default.createDirectory(at: boomDir, withIntermediateDirectories: true)
    let boom = boomDir.appendingPathComponent("boom").path
    try? FileManager.default.removeItem(atPath: boom)
    try? FileManager.default.createSymbolicLink(atPath: boom, withDestinationPath: binary)

    var r = await runProcess(boom, ["--tts", "say", "--tone", "Alex", "Hello", "**there**"], env: env)
    check(r.0 == 0, "boom args exit 0 (\(r.0), \(r.2))")
    check(got.all.last == "speak|Hello **there**|say|Alex", "app got raw text + options: \(got.all.last ?? "")")

    r = await runProcess(boom, [], env: env, stdin: "line one\nline two\n")
    check(r.0 == 0 && got.all.last == "speak|line one\nline two\n|-|-", "stdin is one message, app settings used")

    r = await runProcess(boom, ["needs a voice"], env: env)
    check(r.0 == 1 && r.2.contains("No voice ID set in Sonic Boom"), "no voice ID → exit 1 with a clear message")

    // Who is calling travels with the message (0.10.0).
    let session = env.merging(["CLAUDE_CODE_SESSION_ID": "s1"]) { $1 }
    r = await runProcess(boom, ["hi"], env: session)
    check(callers.all.last == "claude:s1|Claude Code", "boom says which session is calling: \(callers.all.last ?? "")")
    r = await runProcess(boom, ["--from", "Jarvis", "hi"], env: session)
    check(callers.all.last == "from:jarvis|Jarvis", "--from names the speaker")
    let notify = boomDir.appendingPathComponent("notify.sh").path
    try? "#!/bin/bash\n\"\(boom)\" final reply\ntrue\n".write(toFile: notify, atomically: true, encoding: .utf8)
    r = await runProcess("/bin/bash", [notify, #"{"type":"agent-turn-complete","thread-id":"t9"}"#], env: env)
    check(callers.all.last == "codex:t9|Codex", "a Codex notify script is known by its thread: \(callers.all.last ?? "")")
    r = await runProcess(boom, ["crowded"], env: env)
    check(r.0 == 1 && r.2.contains("10 others are already speaking"), "too many speakers → exit 1 with a clear message")

    r = await runProcess(boom, ["--mute"], env: env)
    check(r.0 == 0 && got.all.last?.hasPrefix("mute") == true, "--mute")
    r = await runProcess(boom, ["muted?"], env: env)
    check(r.0 == 3 && r.2.contains("muted"), "muted → exit 3")
    r = await runProcess(boom, ["--status"], env: env)
    check(r.0 == 0 && r.1.contains("muted:  yes") && r.1.contains("engine: cloud"), "--status output")
    check(r.1.contains("cloud key: saved in Settings") && r.1.contains("deepseek key: from your shell (~/.zshrc or ~/.zshenv)"),
          "--status shows where each key comes from")
    check(r.1.contains("compact: yes (pinned on top)"), "--status shows compact mode")
    check(r.1.contains("speaking: 2"), "--status shows how many are speaking")
    check(r.1.contains("deepseek voices: tide, my_voice") && r.1.contains("cloud voices: (none saved)"),
          "--status lists saved voices")
    r = await runProcess(boom, ["--unmute"], env: env)
    check(r.0 == 0 && !muted, "--unmute")
    r = await runProcess(boom, ["--stop"], env: env)
    check(r.0 == 0 && got.all.last?.hasPrefix("stop") == true, "--stop")
    r = await runProcess(boom, ["--dry-run", "## hi"], env: env)
    check(r.0 == 0 && r.1.contains("text:   hi") && got.all.last?.hasPrefix("stop") == true, "--dry-run sends nothing")
    // It knows the length chosen in Settings, without the app (0.12.1).
    let dryHome = FileManager.default.temporaryDirectory.appendingPathComponent("boom-dry-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dryHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dryHome) }
    let long = String(repeating: "a", count: 1200)
    let dryEnv = env.merging(["SONIC_BOOM_HOME": dryHome.path]) { $1 }
    r = await runProcess(boom, ["--dry-run", long], env: dryEnv)
    check(r.1.contains(SpeechController.tooLongNotice), "--dry-run: too long by default")
    try? Data(#"{"maxCharacters":1500}"#.utf8).write(to: dryHome.appendingPathComponent("settings.json"))
    r = await runProcess(boom, ["--dry-run", long], env: dryEnv)
    check(r.1.contains(long), "--dry-run: not with a longer limit chosen")
    r = await runProcess(boom, ["--bogus"], env: env)
    check(r.0 == 2, "usage error → exit 2")
    r = await runProcess(binary, ["--cli", "--help"], env: env)
    check(r.0 == 0 && r.1.contains("Usage: boom"), "--cli flag works without the symlink")

    // The version comes from the app's own Info.plist, the one source of truth.
    let plist = URL(fileURLWithPath: binary).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Info.plist")
    let info = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)) as? [String: Any]
    let version = info?["CFBundleShortVersionString"] as? String ?? "?"
    r = await runProcess(boom, ["--version"], env: env)
    check(r.0 == 0 && r.1 == "Sonic Boom \(version)\n", "--version prints the Info.plist version (\(version))")
    check(info?["CFBundleIdentifier"] as? String == "io.github.frank1ebaby.sonic-boom", "bundle ID is the frozen public one")
    r = await runProcess(boom, ["--help"], env: env)
    check(r.1.contains("--version"), "--help lists --version")
    r = await runProcess(boom, ["--status"], env: env)
    check(r.1.hasPrefix("version: \(version)\n"), "--status starts with the version")

    // Garbage request gets an error reply.
    if let fd = BoomSocket.connect(path) {
        BoomSocket.setTimeout(fd, seconds: 5)
        _ = BoomSocket.writeAll(fd, Data("not json\n".utf8))
        let line = BoomSocket.readLine(fd) ?? Data()
        close(fd)
        check(String(decoding: line, as: UTF8.self).contains("bad request"), "garbage → bad request")
    } else { check(false, "connect for garbage test") }

    server.stop()
    r = await runProcess(boom, ["nobody home"], env: env)
    check(r.0 == 1 && r.2.contains("couldn't reach Sonic Boom"), "app not running → exit 1, no launch in test mode")
    try? FileManager.default.removeItem(at: dir)
    try? FileManager.default.removeItem(at: boomDir)
}

func testConnectionLimit() async {
    section("boom connection limit")
    check(BoomServer.maxConnections == 10, "the app handles at most 10 boom requests at once")
    let dir = URL(fileURLWithPath: "/tmp/boomc-\(getpid())")
    try? FileManager.default.removeItem(at: dir)
    let path = dir.appendingPathComponent("boom.sock").path
    let server = BoomServer(path: path, maxConnections: 2) { request in
        if request.text == "slow" { try? await Task.sleep(nanoseconds: 800_000_000) }
        return BoomReply(ok: true, result: "accepted")
    }
    do { try server.start() } catch { check(false, "server starts: \(error)"); return }
    defer { server.stop(); try? FileManager.default.removeItem(at: dir) }

    // Raw request on a background thread, so the slow ones hold their slots meanwhile.
    @Sendable func ask(_ text: String) async -> String {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                guard let fd = BoomSocket.connect(path) else { done.resume(returning: "no connection"); return }
                defer { close(fd) }
                BoomSocket.setTimeout(fd, seconds: 5)
                _ = BoomSocket.writeAll(fd, BoomSocket.encodeLine(BoomRequest(cmd: .speak, text: text)))
                done.resume(returning: String(decoding: BoomSocket.readLine(fd) ?? Data(), as: UTF8.self))
            }
        }
    }
    async let first = ask("slow")
    async let second = ask("slow")
    try? await Task.sleep(nanoseconds: 250_000_000)
    let busy = await ask("third")
    check(busy.contains("\"ok\":false") && busy.contains("too many boom commands"), "11th-style request is told to retry: \(busy)")
    let slow = await [first, second]
    check(slow.allSatisfy { $0.contains("accepted") }, "requests within the limit still finish")
    let after = await ask("again")
    check(after.contains("accepted"), "slots free up once requests finish")
    // Probes (connect and hang up) while full don't wedge anything.
    async let a = ask("slow")
    async let b = ask("slow")
    try? await Task.sleep(nanoseconds: 250_000_000)
    for _ in 0..<50 { if let fd = BoomSocket.connect(path) { close(fd) } }
    _ = await [a, b]
    let last = await ask("last")
    check(last.contains("accepted"), "50 hang-ups while full: server still answers")
}

func testEngineFactory() {
    section("Engine factory")
    let keys = ["DOUBAO_API_KEY": "a", "DEEPSEEK_API_KEY": "d"]
    let old = ["DOUBAO_APP_KEY": "a", "DOUBAO_ACCESS_KEY": "b"]
    check((try? EngineFactory.make(.cloud, voice: "v", environment: old)) == nil, "the old app/access pair is no longer read")
    let made = try? EngineFactory.make(.cloud, voice: "v", environment: ["DOUBAO_API_KEY": "k"]) as? DoubaoEngine
    check(made?.apiKey == "k" && made?.makeRequest().value(forHTTPHeaderField: "X-Api-Key") == "k"
          && made?.makeRequest().value(forHTTPHeaderField: "X-Api-App-Key") == nil,
          "cloud with an API key sends only X-Api-Key")
    do { _ = try EngineFactory.make(.cloud, voice: "v", environment: [:]); check(false, "no keys throws") } catch {
        check("\(error)".hasPrefix("missing"), "missing keys named")
    }
    check(EngineKind(rawValue: "local") == nil && EngineKind.allCases == [.doubao, .cloud, .deepseek, .elevenlabs, .say], "no local engine")
    // 0.9.0: ElevenLabs, Flash v2.5 by default; the model chosen in Settings comes in a reserved key.
    let eleven = try? EngineFactory.make(.elevenlabs, voice: "hpp4J3VqNfWAUOO0d1Us", environment: ["ELEVENLABS_API_KEY": "e"]) as? ElevenLabsEngine
    let elevenReq = eleven?.makeRequest()
    check(elevenReq?.url?.absoluteString
          == "wss://api.elevenlabs.io/v1/text-to-speech/hpp4J3VqNfWAUOO0d1Us/stream-input?model_id=eleven_flash_v2_5&output_format=pcm_24000"
          && elevenReq?.value(forHTTPHeaderField: "xi-api-key") == "e" && !(elevenReq?.url?.absoluteString.contains("=e&") ?? true),
          "elevenlabs: URL with voice, model and PCM; key only in xi-api-key")
    let multi = try? EngineFactory.make(.elevenlabs, voice: "v", environment: ["ELEVENLABS_API_KEY": "e",
        EngineFactory.elevenLabsModelKey: "eleven_multilingual_v2"]) as? ElevenLabsEngine
    check(multi?.model == .multilingual, "the Settings model is used")
    let odd = try? EngineFactory.make(.elevenlabs, voice: "v", environment: ["ELEVENLABS_API_KEY": "e",
        EngineFactory.elevenLabsModelKey: "eleven_v3"]) as? ElevenLabsEngine
    check(odd?.model == .flash, "an unknown model falls back to Flash v2.5")
    do { _ = try EngineFactory.make(.elevenlabs, voice: "v", environment: [:]); check(false, "elevenlabs without a key throws") } catch {
        check("\(error)" == "missing ELEVENLABS_API_KEY", "elevenlabs names the missing key")
    }
    check(EngineKind.elevenlabs.label == "ElevenLabs" && EngineKind.elevenlabs.defaultVoice == "hpp4J3VqNfWAUOO0d1Us"
          && EngineKind.elevenlabs.builtInNames["hpp4J3VqNfWAUOO0d1Us"] == "Bella"
          && EngineKind.doubao.builtInNames[EngineKind.doubao.defaultVoice] == "团子 Tuanzi"
          && EngineKind.cloud.builtInNames[EngineKind.cloud.defaultVoice] == "Vivi"
          && EngineKind.deepseek.builtInNames == ["stella": "Stella", "tide": "Tide"], "built-in voice names")
    check(Credentials.cloudEngines.contains(.elevenlabs) && Credentials.shellVariables.contains("ELEVENLABS_API_KEY")
          && !Credentials.shellVariables.contains(EngineFactory.elevenLabsModelKey), "ElevenLabs key read from the shell; the model isn't")
    // 0.8.0: Doubao (3.0) is its own engine, reading the same key; 2.0 keeps the id "cloud".
    let three = try? EngineFactory.make(.doubao, voice: "multi_female_tuanzi_v3_uranus_bigtts", environment: keys) as? Doubao3Engine
    let threeReq = three?.makeRequest()
    check(threeReq?.url?.absoluteString
          == "wss://voice.cn-beijing.volces.com/api/v3/text-to-speech/multi_female_tuanzi_v3_uranus_bigtts/streaming-input"
          && threeReq?.value(forHTTPHeaderField: "X-Api-Key") == "a"
          && threeReq?.value(forHTTPHeaderField: "X-Api-Resource-Id") == nil, "doubao (3.0): URL with the voice, X-Api-Key only")
    do { _ = try EngineFactory.make(.doubao, voice: "v", environment: [:]); check(false, "3.0 without a key throws") } catch {
        check("\(error)" == "missing DOUBAO_API_KEY", "3.0 names the missing key")
    }
    check(EngineKind.doubao.label == "Doubao" && EngineKind.cloud.label == "Doubao (legacy)"
          && EngineKind.doubao.defaultVoice == "multi_female_tuanzi_v3_uranus_bigtts"
          && EngineKind.cloud.defaultVoice == "zh_female_vv_uranus_bigtts", "labels and default voices")
    check(Settings().engine == "say", "new settings start on the macOS voice")
    check(Credentials.isComplete(.doubao, in: ["DOUBAO_API_KEY": "k"]) && Credentials.names(.doubao) == ["DOUBAO_API_KEY"],
          "3.0 uses the Doubao key, no resource ID")
    check((try? EngineFactory.make(.deepseek, voice: "stella", environment: keys)) is DeepSeekEngine, "deepseek")
    check((try? EngineFactory.make(.deepseek, voice: "nope", environment: keys)) == nil, "deepseek voice checked")
    let cloud = try? EngineFactory.make(.cloud, voice: "v", environment: keys) as? DoubaoEngine
    let req = cloud?.makeRequest()
    check(req?.url?.absoluteString == EngineFactory.cloudURL && req?.value(forHTTPHeaderField: "X-Api-Key") == "a",
          "cloud request URL + headers")
}

func testSayVoices() {
    section("macOS say voices")
    let sample = """
    Albert              en_US    # Hello! My name is Albert.
    Alice               it_IT    # Ciao! Mi chiamo Alice.
    Eddy (英语（英国）)       en_GB    # Hello! My name is Eddy.
    Eddy (中文（中国大陆）)     zh_CN    # 你好！我叫Eddy。
    Tingting            zh_CN    # 你好！我叫婷婷。
    Tingting            zh_CN    # 你好！我叫婷婷。
    Bad Daddy	en_US # odd spacing
    no hash here        en_US
    """
    let voices = SayRunner.parseVoices(sample)
    check(voices.map(\.name) == ["Albert", "Alice", "Eddy (英语（英国）)", "Eddy (中文（中国大陆）)", "Tingting", "Bad Daddy"],
          "names parsed (\(voices.map(\.name)))")
    check(voices.map(\.locale) == ["en_US", "it_IT", "en_GB", "zh_CN", "zh_CN", "en_US"], "locales parsed")
    // A voice listed twice is kept once; the language suffix macOS may add is ignored when matching (0.8.0).
    check(SayRunner.baseName("Tingting (中文（中国大陆）)") == "Tingting" && SayRunner.baseName("Daniel (English (UK))") == "Daniel"
          && SayRunner.baseName("Daniel") == "Daniel" && SayRunner.baseName("(odd)") == "(odd)", "language suffix dropped")

    let sections = SayRunner.sections(voices, preferredLanguages: ["zh-Hans-CN", "en-CN"],
                                      displayLocale: Locale(identifier: "en_US"))
    check(sections.map(\.locale) == ["zh_CN", "en_GB", "en_US", "it_IT"], "preferred languages first (\(sections.map(\.locale)))")
    check(sections.first?.voices.map(\.name) == ["Eddy (中文（中国大陆）)", "Tingting"], "voices sorted in a section")
    check(sections.first?.title == "Chinese (China mainland)" || sections.first?.title == "Chinese (China)",
          "section title in the display language (\(sections.first?.title ?? ""))")

    // 0.9.1 (R2-01): which macOS voice a failed cloud message falls back to.
    let zh = SayVoice(name: "Tingting", locale: "zh_CN"), tw = SayVoice(name: "Meijia", locale: "zh_TW")
    let en = SayVoice(name: "Daniel (English (UK))", locale: "en_GB")
    let all = [en, tw, zh]
    check(SayRunner.fallbackVoice(for: "Hello", chosen: "Daniel", installed: all) == "Daniel"
          && SayRunner.fallbackVoice(for: "Hello", chosen: "", installed: all) == "", "English text: the chosen voice (or default)")
    check(SayRunner.fallbackVoice(for: "早上好。今天是 Friday.", chosen: "Daniel", installed: all) == "Tingting"
          && SayRunner.fallbackVoice(for: "这是本机语音。", chosen: "", installed: all) == "Tingting",
          "Chinese text with a non-Chinese voice: an installed Chinese voice, zh_CN first")
    check(SayRunner.fallbackVoice(for: "这是本机语音。", chosen: "Meijia", installed: all) == "Meijia",
          "Chinese text with a Chinese voice chosen: kept")
    check(SayRunner.fallbackVoice(for: "这是本机语音。", chosen: "Daniel", installed: [en]) == "Daniel",
          "no Chinese voice installed: the chosen voice")

    let installed = SayRunner.installedVoices()
    check(installed.count > 10 && installed.contains { $0.locale.hasPrefix("en") }, "real say -v ? parsed (\(installed.count))")
}

func testCredentials() {
    section("Credentials")
    check(Credentials.shellVariables == ["DOUBAO_API_KEY", "DOUBAO_RESOURCE_ID", "DEEPSEEK_API_KEY", "ELEVENLABS_API_KEY",
                                         "SONIC_BOOM_NO_UPDATE_CHECK"],
          "only Sonic Boom's variables are read from the shell")
    func payload(_ entries: [String]) -> Data {
        var d = Data("noise\u{0}__SONIC_BOOM_ENV_BEGIN__\u{0}".utf8)
        for e in entries { d.append(Data(e.utf8)); d.append(0) }
        d.append(Data("__SONIC_BOOM_ENV_END__\u{0}".utf8))
        return d
    }
    let parsed = ShellEnvironment.parse(payload(["GITHUB_TOKEN=ghp-secret", "DOUBAO_API_KEY=k=1", "PATH=/bin",
                                                 "AWS_SECRET_ACCESS_KEY=aws", "SONIC_BOOM_NO_UPDATE_CHECK=1"]),
                                        keeping: Credentials.shellVariables)
    check(parsed == ["DOUBAO_API_KEY": "k=1", "SONIC_BOOM_NO_UPDATE_CHECK": "1"],
          "shell: other secrets dropped, ours kept (\(parsed?.keys.sorted() ?? []))")
    check(ShellEnvironment.parse(payload(["GITHUB_TOKEN=x"]), keeping: Credentials.shellVariables) == [:],
          "shell read but nothing of ours → empty, not a failure")
    check(ShellEnvironment.parse(payload([]), keeping: Credentials.shellVariables) == nil
          && ShellEnvironment.parse(Data("no markers".utf8), keeping: Credentials.shellVariables) == nil,
          "no environment printed → nil")
    check(ShellEnvironment.keeping(Credentials.shellVariables, from: ["HOME": "/h", "DEEPSEEK_API_KEY": "d", "TOKEN": "t"])
          == ["DEEPSEEK_API_KEY": "d"], "fallback environment is filtered the same way")
    let app = [Credentials.doubaoAPIKey: "api-1", Credentials.doubaoResourceID: "res-1"]
    check(Credentials.isComplete(.cloud, in: [Credentials.doubaoAPIKey: "api-2"]), "Doubao: API key")
    check(!Credentials.isComplete(.cloud, in: ["DOUBAO_APP_KEY": "a", "DOUBAO_ACCESS_KEY": "b"]),
          "Doubao: the old app/access pair is not enough")
    check(Credentials.retiredNames(.cloud) == ["DOUBAO_APP_KEY", "DOUBAO_ACCESS_KEY"]
          && Credentials.retiredNames(.deepseek).isEmpty, "retired names are only Doubao's old pair")
    check(!Credentials.isComplete(.cloud, in: [Credentials.doubaoAPIKey: "  "]), "blank keys don't count")
    check(!Credentials.isComplete(.deepseek, in: [:]) && Credentials.isComplete(.deepseek, in: [Credentials.deepSeekAPIKey: "d"]),
          "DeepSeek: API key")

    // Saved Doubao keys replace every Doubao variable from the shell, never a mix.
    let shell = [Credentials.doubaoAPIKey: "shell-api", Credentials.doubaoResourceID: "shell-res",
                 Credentials.deepSeekAPIKey: "shell-ds", "PATH": "/bin"]
    let merged = Credentials.merge(saved: app, shell: shell)
    check(merged[Credentials.doubaoAPIKey] == "api-1" && merged[Credentials.doubaoResourceID] == "res-1",
          "saved Doubao set wins over the shell's")
    let noResource = Credentials.merge(saved: [Credentials.doubaoAPIKey: "api-1"], shell: shell)
    check(noResource[Credentials.doubaoResourceID] == nil, "a saved set leaves no shell leftovers")
    check(merged[Credentials.deepSeekAPIKey] == "shell-ds" && merged["PATH"] == "/bin", "other variables kept")
    let partial = Credentials.merge(saved: [Credentials.doubaoResourceID: "only"], shell: shell)
    check(partial[Credentials.doubaoAPIKey] == "shell-api" && partial[Credentials.doubaoResourceID] == "shell-res",
          "an incomplete saved set is ignored")
    check(Credentials.source(.cloud, saved: app, shell: shell) == .saved
          && Credentials.source(.deepseek, saved: app, shell: shell) == .shell
          && Credentials.source(.deepseek, saved: [:], shell: [:]) == .none, "sources")
    check(Credentials.masked("sk-abcdef1234") == "••••1234", "masked key shows the last 4")
    if let engine = try? EngineFactory.make(.cloud, voice: "v", environment: merged) as? DoubaoEngine {
        check(engine.apiKey == "api-1" && engine.resourceID == "res-1", "the engine uses the saved API key and resource")
    }

    // A real Keychain round trip under a throwaway item.
    let store = KeychainStore(service: "Sonic Boom test \(UUID().uuidString)")
    do {
        let empty = try store.load()
        check(empty.isEmpty, "Keychain: nothing saved yet")
        try store.save(app)
        let first = try store.load()
        check(first == app, "Keychain: saved and read back")
        let api = [Credentials.doubaoAPIKey: "api-2"]
        try store.save(api)
        let second = try store.load()
        check(second == api, "Keychain: replaced")
        try store.save([:])
        let removed = try store.load()
        check(removed.isEmpty, "Keychain: removed")
    } catch {
        check(false, "Keychain round trip (\(error))")
        try? store.save([:])
    }
    check(KeychainStore(home: SonicBoomHome(environment: [:])).service == "Sonic Boom", "real home uses \"Sonic Boom\"")
    check(KeychainStore(home: SonicBoomHome(root: URL(fileURLWithPath: "/tmp/x"))).service == "Sonic Boom (/tmp/x)",
          "test homes get their own item")
}

func tempFolder(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func perms(_ url: URL) -> Int {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? -1
}

func testHomeAndSettings() {
    section("Home folder and settings.json")
    let defaultHome = SonicBoomHome(environment: [:])
    check(defaultHome.root.path == NSHomeDirectory() + "/.sonic-boom", "default is ~/.sonic-boom")
    check(defaultHome.socketPath.hasSuffix("/.sonic-boom/boom.sock")
          && defaultHome.speechLogURL.path.hasSuffix("/.sonic-boom/logs/speech.log")
          && defaultHome.settingsURL.path.hasSuffix("/.sonic-boom/settings.json"), "layout")
    check(SonicBoomHome(environment: ["SONIC_BOOM_HOME": "/x/y"]).root.path == "/x/y", "SONIC_BOOM_HOME override")
    check(SpeechLog().url == defaultHome.speechLogURL, "log defaults into the home folder")

    let root = tempFolder("boom-home")
    let home = SonicBoomHome(root: root.appendingPathComponent("h"))
    let store = SettingsStore(url: home.settingsURL)
    check(store.settings == Settings(), "defaults when no file")
    check(!FileManager.default.fileExists(atPath: home.settingsURL.path), "nothing written until a change")
    store.update { $0.engine = "say"; $0.voices["say"] = "Alex"; $0.muted = true; $0.windowFrame = "1 2 3 4" }
    let reloaded = SettingsStore(url: home.settingsURL).settings
    check(reloaded.engine == "say" && reloaded.voices == ["say": "Alex"] && reloaded.muted && reloaded.windowFrame == "1 2 3 4",
          "round trip")
    check(perms(home.settingsURL) == 0o600 && perms(home.root) == 0o700, "settings 0600, folder 0700")
    check(!reloaded.compact && reloaded.compactFrame == nil, "compact is off by default")
    // 0.9.1 (R2-02): a layout's saved rect is read from the frame string itself.
    check(SavedFrame.rect(from: "239 460 379 156 0 0 1728 1084 ") == NSRect(x: 239, y: 460, width: 379, height: 156)
          && SavedFrame.rect(from: "1 2 0 4") == nil && SavedFrame.rect(from: "junk") == nil,
          "saved window rect parsed")
    store.update { $0.compact = true; $0.compactFrame = "5 6 380 160" }
    let compact = SettingsStore(url: home.settingsURL).settings
    check(compact.compact && compact.compactFrame == "5 6 380 160" && compact.windowFrame == "1 2 3 4",
          "compact and its own frame saved")
    let legacy = try? JSONDecoder().decode(Settings.self, from: Data(#"{"keepOnTop": true}"#.utf8))
    check(legacy?.compact == true, "0.3.4's keepOnTop becomes compact")
    let saved = String(decoding: (try? JSONEncoder().encode(compact)) ?? Data(), as: UTF8.self)
    check(!saved.contains("keepOnTop"), "keepOnTop is no longer written")

    section("saved voices")
    check(compact.savedVoices.isEmpty, "no saved voices in an older file")
    store.update { $0.savedVoices["deepseek"] = ["tide", "my_voice"] }
    check(SettingsStore(url: home.settingsURL).settings.savedVoices == ["deepseek": ["tide", "my_voice"]],
          "saved voices round-trip in order")
    func add(_ id: String, _ engine: EngineKind, _ list: [String]) -> Result<[String], SavedVoices.AddError> {
        SavedVoices.adding(id, for: engine, to: list)
    }
    check(add("  my_voice \n", .deepseek, ["a"]) == .success(["a", "my_voice"]), "add trims and appends")
    check(add("   ", .deepseek, []) == .failure(.empty), "add refuses empty")
    check(add("two words", .deepseek, []) == .failure(.hasSpaces), "add refuses spaces")
    check(add("stella", .deepseek, []) == .failure(.builtIn) && add("tide", .deepseek, []) == .failure(.builtIn),
          "add refuses DeepSeek's built-in voices")
    check(add("zh_female_vv_uranus_bigtts", .cloud, []) == .failure(.builtIn), "add refuses Doubao's built-in voice")
    check(add("multi_female_tuanzi_v3_uranus_bigtts", .doubao, []) == .failure(.builtIn)
          && add("zh_female_vv_uranus_bigtts", .doubao, []) == .success(["zh_female_vv_uranus_bigtts"]),
          "3.0 and 2.0 voice lists are separate")
    check(add("my_voice", .deepseek, ["my_voice"]) == .failure(.duplicate), "add refuses duplicates")
    check(EngineKind.deepseek.builtInVoices == ["stella", "tide"]
          && EngineKind.cloud.builtInVoices == [EngineKind.cloud.defaultVoice]
          && Credentials.cloudEngines.allSatisfy { $0.builtInVoices.first == $0.defaultVoice },
          "built-in voices start with the default")
    check(add("new", .cloud, (0..<SavedVoices.limit).map { "v\($0)" }) == .failure(.full), "add stops at the limit")
    check(add("Alex", .say, []) == .failure(.notSupported), "add refuses the built-in voice")
    check(SavedVoices.stored("stella", for: .deepseek) == nil && SavedVoices.stored(" ", for: .cloud) == nil
          && SavedVoices.stored("tide", for: .deepseek) == "tide" && SavedVoices.stored("Alex", for: .say) == "Alex",
          "only non-default voices are stored")
    check(SavedVoices.cleanedInUse(["cloud": EngineKind.cloud.defaultVoice, "deepseek": "tide", "local": "x"])
          == ["deepseek": "tide"], "stored defaults and unknown engines are dropped")
    check(SavedVoices.cleaned(["deepseek": ["tide", "a", "a", "stella"], "say": ["Alex"], "cloud": []])
          == ["deepseek": ["a"]], "cleaning drops built-ins, repeats, other engines and empty lists")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: home.root.path)) ?? []
    check(names == ["settings.json"], "no temp file left behind (\(names))")

    try? Data(#"{"engine":"deepseek"}"#.utf8).write(to: home.settingsURL)
    let partial = SettingsStore(url: home.settingsURL)
    check(partial.settings.engine == "deepseek" && !partial.settings.muted && partial.settings.voices.isEmpty,
          "missing keys use defaults")

    try? Data("{not json".utf8).write(to: home.settingsURL)
    let bad = SettingsStore(url: home.settingsURL)
    check(bad.recoveredFromBadFile && bad.settings == Settings(), "bad file → defaults")

    // Settings ▸ General (0.12.1).
    func decoded(_ json: String) -> Settings? { try? JSONDecoder().decode(Settings.self, from: Data(json.utf8)) }
    let older = decoded("{}")
    check(older?.maxCharacters == 800 && older?.maxTogether == 10 && older?.cloudFallback == true, "an older file keeps how it was")
    let chosen = decoded(#"{"maxCharacters":3000,"maxTogether":4,"cloudFallback":false}"#)
    check(chosen?.maxCharacters == 3000 && chosen?.maxTogether == 4 && chosen?.cloudFallback == false, "the choices are read")
    let odd = decoded(#"{"maxCharacters":999999,"maxTogether":500}"#), low = decoded(#"{"maxTogether":0}"#)
    check(odd?.maxCharacters == 40_000 && odd?.maxTogether == 10 && low?.maxTogether == 1, "a hand-edited file can't go past what's allowed")
    let typed = ["1": 1, "1,500": 1500, " 2 000 ": 2000, "40000": 40_000]
    check(typed.allSatisfy { SpeakingLimits.length(typed: $0) == $1 }, "any length up to 40,000 can be typed")
    check(["", "0", "-5", "40001", "abc", "8e2", "٨٠٠", "99999999999999999999"].allSatisfy { SpeakingLimits.length(typed: $0) == nil }, "anything else can't")
    check(FileManager.default.fileExists(atPath: home.settingsURL.path + ".bad"), "bad file kept as settings.json.bad")
    try? FileManager.default.removeItem(at: root)
}

func testLogRotation() {
    section("Log rotation")
    let root = tempFolder("boom-log")
    let log = SpeechLog(url: root.appendingPathComponent("logs/speech.log"), maxBytes: 200)
    for i in 0..<12 { log.write(["n": "\(i)", "pad": String(repeating: "x", count: 30)]) }
    log.flush()
    let current = (try? String(contentsOf: log.url, encoding: .utf8)) ?? ""
    let old = (try? String(contentsOf: log.url.appendingPathExtension("1"), encoding: .utf8)) ?? ""
    let size = (try? FileManager.default.attributesOfItem(atPath: log.url.path)[.size] as? Int) ?? 0
    check(size < 200 + 80 && !old.isEmpty, "rotated at the limit (\(size) bytes)")
    check(current.contains("n=11") && !current.contains("n=0 "), "newest lines in speech.log")
    check(perms(log.url.deletingLastPathComponent()) == 0o700 && perms(log.url) == 0o600, "logs 0700, log 0600")
    let files = (try? FileManager.default.contentsOfDirectory(atPath: log.url.deletingLastPathComponent().path)) ?? []
    check(Set(files) == ["speech.log", "speech.log.1"], "one old file kept (\(files))")
    try? FileManager.default.removeItem(at: root)
}

func testUpdates() async {
    section("Updates (0.5.1)")
    typealias V = Updates.Version
    check(V("v0.5.2")?.description == "0.5.2" && V("0.5.2")?.description == "0.5.2", "versions: v prefix")
    check(V("v0.6.0-beta") == nil && V("latest") == nil && V("") == nil && V("1..2") == nil && V("1.2.3.4.5") == nil,
          "versions: only plain numbers")
    check(V("0.10.0")! > V("0.9.9")! && V("1.0")! == V("1.0.0")! && V("0.5.1")! < V("0.5.2")!, "versions: compared as numbers")
    check(Updates.isNewer("0.5.2", than: "0.5.1") && !Updates.isNewer("0.5.1", than: "0.5.1")
          && !Updates.isNewer("0.5.0", than: "0.5.1") && !Updates.isNewer(nil, than: "0.5.1")
          && !Updates.isNewer("0.6.0-beta", than: "0.5.1"), "isNewer")

    // The releases API's answer.
    check(Updates.latestTag(from: Data(#"{"tag_name":"v0.5.2","name":"x"}"#.utf8)) == "v0.5.2", "tag from JSON")
    check(Updates.latestTag(from: Data(#"{"tag_name":"nightly"}"#.utf8)) == nil
          && Updates.latestTag(from: Data("not json".utf8)) == nil, "bad JSON or tag → nil")
    check(Updates.tag(status: 404, data: nil) == .failure(.noRelease) && Updates.tag(status: 500, data: nil) == .failure(.http(500))
          && Updates.tag(status: 200, data: Data(#"{"tag_name":"v1.0.0"}"#.utf8)) == .success("v1.0.0"), "HTTP status handling")

    // Where to look: overrides only in test mode.
    let overrides = ["SONIC_BOOM_RELEASES_URL": "file:///tmp/x.json", "SONIC_BOOM_REPO_URL": "file:///tmp/r.git"]
    check(Updates.releasesURL(environment: overrides).absoluteString == Updates.latestRelease
          && Updates.repositoryURL(environment: overrides) == Updates.repository, "overrides ignored without the test switch")
    var testing = overrides
    testing[Updates.testVariable] = "1"
    check(Updates.releasesURL(environment: testing).absoluteString == "file:///tmp/x.json"
          && Updates.repositoryURL(environment: testing) == "file:///tmp/r.git", "overrides used with the test switch")
    check(Updates.latestRelease == "https://api.github.com/repos/frank1ebaby/SonicBoom/releases/latest"
          && Updates.repository == "https://github.com/frank1ebaby/SonicBoom.git", "the real repository")

    // A file:// stand-in goes through the same fetch code (app and boom).
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sb-updates-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let json = dir.appendingPathComponent("latest.json")
    try? Data(#"{"tag_name":"v9.9.9"}"#.utf8).write(to: json)
    var env = [Updates.testVariable: "1", "SONIC_BOOM_RELEASES_URL": json.absoluteString]
    let fetched = await Updates.fetchLatestTag(environment: env, currentVersion: "0.5.1")
    check(fetched == .success("v9.9.9"), "fetch from a file:// stand-in (async)")
    check(BoomUpdate.fetchLatestTag(environment: env, currentVersion: "0.5.1") == .success("v9.9.9"), "fetch from a file:// stand-in (boom)")
    env["SONIC_BOOM_RELEASES_URL"] = dir.appendingPathComponent("missing.json").absoluteString
    if case .failure = BoomUpdate.fetchLatestTag(environment: env, currentVersion: "0.5.1") {
        check(true, "a missing stand-in fails cleanly")
    } else { check(false, "a missing stand-in fails cleanly") }
    let request = Updates.request(environment: [:], currentVersion: "0.5.1")
    check(request.value(forHTTPHeaderField: "User-Agent") == "SonicBoom/0.5.1" && request.value(forHTTPHeaderField: "Authorization") == nil,
          "plain User-Agent, no token")

    // The cache.
    let cacheURL = dir.appendingPathComponent("home/update.json")
    check(Updates.loadCache(cacheURL) == Updates.Cache(), "no cache → empty")
    let stamp = Date(timeIntervalSince1970: 1_800_000_000)
    let cache = Updates.Cache(lastChecked: stamp, latestVersion: "0.5.2", cliNotified: "0.5.2", dismissed: nil)
    Updates.saveCache(cache, to: cacheURL)
    check(Updates.loadCache(cacheURL) == cache, "cache round trip")
    let mode = (try? FileManager.default.attributesOfItem(atPath: cacheURL.path)[.posixPermissions] as? Int) ?? 0
    check(mode == 0o600, "cache is 0600")
    try? Data("{broken".utf8).write(to: cacheURL)
    check(Updates.loadCache(cacheURL) == Updates.Cache(), "broken cache → empty")

    // Rules.
    let now = Date()
    check(Updates.isDue(lastChecked: nil, now: now) && Updates.isDue(lastChecked: now.addingTimeInterval(-25 * 3600), now: now)
          && !Updates.isDue(lastChecked: now.addingTimeInterval(-3600), now: now)
          && Updates.isDue(lastChecked: now.addingTimeInterval(3600), now: now), "once a day (and a clock that went back)")
    check(Updates.isEnabled(setting: true, environment: [:]) && !Updates.isEnabled(setting: false, environment: [:])
          && !Updates.isEnabled(setting: true, environment: [Updates.offVariable: "1"])
          && !Updates.isEnabled(setting: true, environment: [Updates.offVariable: "YES"])
          && Updates.isEnabled(setting: true, environment: [Updates.offVariable: "0"]), "off switch: setting and environment")
    var c = Updates.Cache(latestVersion: "0.5.2")
    check(Updates.available(c, current: "0.5.1") == "0.5.2" && Updates.available(c, current: "0.5.2") == nil, "available")
    check(Updates.pendingNotice(c, current: "0.5.1") == "0.5.2", "boom notice pending")
    c.cliNotified = "0.5.2"
    check(Updates.pendingNotice(c, current: "0.5.1") == nil, "boom notice only once per version")
    c.latestVersion = "0.5.3"
    check(Updates.pendingNotice(c, current: "0.5.1") == "0.5.3", "a newer version is announced again")
    check(Updates.barVersion(c, current: "0.5.1") == "0.5.3", "bar shows")
    c.dismissed = "0.5.3"
    check(Updates.barVersion(c, current: "0.5.1") == nil, "Later hides the bar for that version")
    c.latestVersion = "0.5.4"
    check(Updates.barVersion(c, current: "0.5.1") == "0.5.4", "the bar comes back for a newer one")
    check(Updates.notice("0.5.2", current: "0.5.1") == "Sonic Boom 0.5.2 is available (you have 0.5.1). Run: boom --update",
          "notice text")

    // The reply field.
    let reply = BoomReply(ok: true, update: "0.5.2")
    let decoded = try? JSONDecoder().decode(BoomReply.self, from: JSONEncoder().encode(reply))
    check(decoded?.update == "0.5.2", "BoomReply.update round trip")
    check((try? JSONDecoder().decode(BoomReply.self, from: Data(#"{"ok":true}"#.utf8)))?.update == nil, "older replies decode")

    // boom --update: where it installs.
    let home = "/Users/someone"
    let h = ["HOME": home]
    check(BoomUpdate.location(of: URL(fileURLWithPath: "/Applications/Sonic Boom.app"), environment: h) == .system
          && BoomUpdate.location(of: URL(fileURLWithPath: home + "/Applications/Sonic Boom.app"), environment: h) == .user
          && BoomUpdate.location(of: URL(fileURLWithPath: "/src/sonic-boom/build/Sonic Boom.app"), environment: h) == nil
          && BoomUpdate.location(of: URL(fileURLWithPath: "/Applications/Other.app"), environment: h) == nil,
          "installed locations (a build folder doesn't count)")
    check(BoomUpdate.installArguments(.user) == ["--user"] && BoomUpdate.installArguments(.system).isEmpty, "install.sh gets --user for ~/Applications")
    check(BoomUpdate.location(of: URL(fileURLWithPath: "/tmp/x/SystemApps/Sonic Boom.app"),
                              environment: ["HOME": home, "SONIC_BOOM_SYSTEM_APPS": "/tmp/x/SystemApps"]) == nil
          && BoomUpdate.location(of: URL(fileURLWithPath: "/tmp/x/SystemApps/Sonic Boom.app"),
                                 environment: ["HOME": home, "SONIC_BOOM_INSTALL_TEST": "1", "SONIC_BOOM_SYSTEM_APPS": "/tmp/x/SystemApps"]) == .system,
          "the stand-in /Applications counts only in test mode")
    let temp = BoomUpdate.makeTempFolder(["TMPDIR": dir.path])
    check(temp?.lastPathComponent.hasPrefix("sonic-boom-update.") == true && temp.map { FileManager.default.fileExists(atPath: $0.path) } == true,
          "temp folder made")
    if let temp { BoomUpdate.removeTempFolder(temp); check(!FileManager.default.fileExists(atPath: temp.path), "temp folder removed") }
    let keep = dir.appendingPathComponent("keep-me")
    try? FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
    BoomUpdate.removeTempFolder(keep)
    check(FileManager.default.fileExists(atPath: keep.path), "only its own temp folders are removed")
}

func linkOK(_ r: Result<Void, BoomLink.LinkError>) -> Bool { if case .success = r { return true }; return false }
func linkError(_ r: Result<Void, BoomLink.LinkError>) -> BoomLink.LinkError? { if case .failure(let e) = r { return e }; return nil }

func testDistribution() {
    section("Copy kind and the boom link (0.7.0)")
    let root = tempFolder("boom-dist")
    let fm = FileManager.default
    func makeApp(_ folder: String, release: Bool) -> URL {
        let app = root.appendingPathComponent(folder).appendingPathComponent("Sonic Boom.app")
        try? fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": "io.github.frank1ebaby.sonic-boom"]
        if release { info[Distribution.infoKey] = "release" }
        (info as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
        fm.createFile(atPath: app.appendingPathComponent("Contents/MacOS/SonicBoom").path, contents: Data())
        return app
    }
    let a = makeApp("A", release: true), b = makeApp("B", release: false)
    check(Distribution.kind(of: a) == .release && Distribution.kind(of: b) == .source, "kind from Info.plist")
    check(Distribution.kind(of: root.appendingPathComponent("missing.app")) == .source, "no Info.plist → source")
    check(Distribution.isTemporaryLocation(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/Sonic Boom.app"))
          && Distribution.isTemporaryLocation(URL(fileURLWithPath: "/Volumes/Sonic Boom/Sonic Boom.app"))
          && !Distribution.isTemporaryLocation(URL(fileURLWithPath: "/Applications/Sonic Boom.app")),
          "translocated and /Volumes paths are temporary")

    let home = root.appendingPathComponent("home").path
    let link = BoomLink.path(home: home)
    check(BoomLink.status(app: a, home: home) == .missing, "no link → missing")
    check(linkOK(BoomLink.remove(app: a, home: home)), "removing a missing link is fine")
    check(linkOK(BoomLink.install(app: a, home: home)), "install makes ~/.local/bin and the link")
    check((try? fm.destinationOfSymbolicLink(atPath: link)) == BoomLink.target(app: a), "link points at A's executable")
    check(BoomLink.status(app: a, home: home) == .installed, "A sees it as installed")
    if case .otherCopy = BoomLink.status(app: b, home: home) { check(true, "") } else { check(false, "B sees another copy") }
    check(linkOK(BoomLink.install(app: b, home: home)) && BoomLink.status(app: b, home: home) == .installed,
          "Use This Copy repoints it at B")
    check(!fm.fileExists(atPath: BoomLink.folder(home: home) + "/.boom.\(getpid()).tmp"), "no temp link left behind")
    check(linkOK(BoomLink.remove(app: a, home: home)) && BoomLink.status(app: a, home: home) == .missing,
          "remove takes away our link (even one to another copy)")
    // 0.9.1 (R2-14): our link to a copy that's gone (the app was moved) is told apart and repaired.
    let movedAway = root.appendingPathComponent("Moved/Sonic Boom.app")
    try? fm.createDirectory(atPath: BoomLink.folder(home: home), withIntermediateDirectories: true)
    try? fm.createSymbolicLink(atPath: link, withDestinationPath: BoomLink.target(app: movedAway))
    check(BoomLink.status(app: a, home: home) == .gone(BoomLink.target(app: movedAway)), "a link to a missing copy is gone, not another copy")
    check(linkOK(BoomLink.install(app: a, home: home)) && BoomLink.status(app: a, home: home) == .installed,
          "Use This Copy repairs a link to a missing copy")
    check(linkOK(BoomLink.remove(app: a, home: home)), "removed again")
    let translocated = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/Sonic Boom.app")
    check(linkError(BoomLink.install(app: translocated, home: home)) == .temporaryLocation
          && BoomLink.status(app: a, home: home) == .missing, "never links to a temporary location")

    // Something else's boom: a file, and a link elsewhere. Never replaced or removed.
    fm.createFile(atPath: link, contents: Data("#!/bin/sh\n".utf8))
    check(BoomLink.status(app: a, home: home) == .foreign, "a plain file is foreign")
    check(linkError(BoomLink.install(app: a, home: home)) == .notOurs && linkError(BoomLink.remove(app: a, home: home)) == .notOurs,
          "a foreign file is left alone")
    check((try? String(contentsOfFile: link, encoding: .utf8)) == "#!/bin/sh\n", "…and unchanged")
    try? fm.removeItem(atPath: link)
    try? fm.createSymbolicLink(atPath: link, withDestinationPath: "/opt/homebrew/bin/boom")
    check(BoomLink.status(app: a, home: home) == .foreign
          && linkError(BoomLink.install(app: a, home: home)) == .notOurs
          && (try? fm.destinationOfSymbolicLink(atPath: link)) == "/opt/homebrew/bin/boom", "a foreign link is left alone")
    try? fm.removeItem(atPath: link)

    check(BoomLink.isOnPath("/usr/bin:\(home)/.local/bin:/bin", home: home), "PATH with ~/.local/bin")
    check(BoomLink.isOnPath("$HOME/.local/bin:/bin", home: home) && BoomLink.isOnPath("\(home)/.local/bin/", home: home),
          "$HOME and trailing slash spellings")
    check(!BoomLink.isOnPath("/usr/bin:/bin", home: home) && !BoomLink.isOnPath(nil, home: home)
          && !BoomLink.isOnPath("\(home)/.local/binx", home: home), "PATH without it")
    check(BoomLink.pathCommand == #"echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc"#, "the PATH line")

    var settings = Settings()
    check(!settings.boomPromptAnswered, "the boom offer hasn't been answered by default")
    settings.boomPromptAnswered = true
    let data = try! JSONEncoder().encode(settings)
    check((try? JSONDecoder().decode(Settings.self, from: data))?.boomPromptAnswered == true, "the answer round-trips")
    check((try? JSONDecoder().decode(Settings.self, from: Data("{}".utf8)))?.boomPromptAnswered == false,
          "older settings.json files read as not answered")
}

func testReleaseUpdate(binary: String) {
    section("Release updates (0.7.0)")
    let sha = String(repeating: "ab", count: 32)
    let json = """
    {"tag_name": "v0.7.1", "assets": [
      {"name": "Sonic-Boom-0.7.1.zip", "size": 1234, "digest": "sha256:\(sha.uppercased())",
       "browser_download_url": "https://github.com/frank1ebaby/SonicBoom/releases/download/v0.7.1/Sonic-Boom-0.7.1.zip"},
      {"name": "SHA256SUMS", "size": 90,
       "browser_download_url": "https://github.com/frank1ebaby/SonicBoom/releases/download/v0.7.1/SHA256SUMS"},
      {"name": "broken"}
    ]}
    """
    let release = ReleaseUpdate.release(from: Data(json.utf8))
    check(release?.tag == "v0.7.1" && release?.version == "0.7.1", "release tag and version")
    check(release?.assets.count == 2, "assets without a name or URL are skipped")
    check(release?.assets.first?.sha256 == sha && release?.assets.first?.size == 1234, "GitHub's digest, lowercased")
    check(release?.assets.last?.sha256 == nil, "no digest → nil")
    check(ReleaseUpdate.release(from: Data(#"{"tag_name": "v1.0-beta"}"#.utf8)) == nil
          && ReleaseUpdate.release(from: Data("nope".utf8)) == nil, "unusable answers")
    check(ReleaseUpdate.assetName("0.7.1") == "Sonic-Boom-0.7.1.zip", "zip name")

    let ours = URL(string: "https://github.com/frank1ebaby/SonicBoom/releases/download/v0.7.1/x.zip")!
    check(ReleaseUpdate.isAllowedDownload(ours, environment: [:]), "our release downloads are allowed")
    for bad in ["https://github.com/someone/SonicBoom/releases/download/v0.7.1/x.zip",
                "http://github.com/frank1ebaby/SonicBoom/releases/download/v0.7.1/x.zip",
                "https://github.com/frank1ebaby/SonicBoom/releases/download.evil.com/x.zip",
                "https://evil.com/https://github.com/frank1ebaby/SonicBoom/releases/download/x.zip"] {
        check(!ReleaseUpdate.isAllowedDownload(URL(string: bad)!, environment: [:]), "refused: \(bad)")
    }
    let file = URL(fileURLWithPath: "/tmp/x.zip")
    check(!ReleaseUpdate.isAllowedDownload(file, environment: [:])
          && ReleaseUpdate.isAllowedDownload(file, environment: ["SONIC_BOOM_UPDATE_TEST": "1"]), "file:// only in test mode")

    let sums = "\(sha)  Sonic-Boom-0.7.1.zip\n\(String(repeating: "cd", count: 32)) *other.zip\nbad line\n"
    check(ReleaseUpdate.checksum(for: "Sonic-Boom-0.7.1.zip", in: sums) == sha, "SHA256SUMS lookup")
    check(ReleaseUpdate.checksum(for: "other.zip", in: sums) == String(repeating: "cd", count: 32), "binary-mode * prefix")
    check(ReleaseUpdate.checksum(for: "missing.zip", in: sums) == nil
          && ReleaseUpdate.checksum(for: "x", in: "zz  x") == nil, "missing or malformed → nil")
    check(ReleaseUpdate.sha256(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
          "SHA-256")

    // A self-built (ad-hoc) copy never accepts a replacement: it has no certificate to match.
    if !binary.isEmpty {
        let app = URL(fileURLWithPath: binary).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        check(ReleaseUpdate.signatureProblem(new: app, current: app) == "this copy isn't certificate-signed",
              "ad-hoc copies refuse every update zip")
        let result = ReleaseUpdate.run(app: app, currentVersion: "0.0.1", environment: [:])
        check(result == .failure(.notRelease), "a source copy is sent to the source update")
    }
    let root = tempFolder("boom-staging")
    let staging = ReleaseUpdate.makeStaging(in: root)
    check(staging?.lastPathComponent.hasPrefix(".sonic-boom-update.") == true
          && staging?.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
          "staging folder beside the app")
    if let staging {
        ReleaseUpdate.removeStaging(root)   // not a staging folder: refused
        check(FileManager.default.fileExists(atPath: root.path), "removeStaging refuses other folders")
        ReleaseUpdate.removeStaging(staging)
        check(!FileManager.default.fileExists(atPath: staging.path), "removeStaging removes its own")
    }
}

func testMigration() {
    section("Migration from 0.2.0's ~/Library files")
    let fm = FileManager.default
    let root = tempFolder("boom-mig")
    let library = root.appendingPathComponent("Library")
    let home = SonicBoomHome(root: root.appendingPathComponent(".sonic-boom"))
    let domain = "boom-mig-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defaults.setPersistentDomain(["engine": "deepseek", "tone.cloud": "ICL_voice", "tone.deepseek": "tide",
                                  "tone.say": "", "muted": true, "NSWindow Frame main": "1 2 3 4"], forName: domain)
    let oldLogDir = library.appendingPathComponent("Logs/Sonic Boom")
    try? fm.createDirectory(at: oldLogDir, withIntermediateDirectories: true)
    try? Data("2026-12-15 old line\n".utf8).write(to: oldLogDir.appendingPathComponent("speech.log"))
    for path in ["Application Support/Sonic Boom", "Caches/local.sonic-boom.app", "HTTPStorages/local.sonic-boom.app",
                 "Logs/Other App", "Caches/other.app"] {
        try? fm.createDirectory(at: library.appendingPathComponent(path), withIntermediateDirectories: true)
    }
    try? fm.createDirectory(at: library.appendingPathComponent("Preferences"), withIntermediateDirectories: true)
    try? Data("plist".utf8).write(to: library.appendingPathComponent("Preferences/\(domain).plist"))
    try? Data("keep".utf8).write(to: library.appendingPathComponent("Preferences/other.app.plist"))

    let migration = LegacyMigration(home: home, library: library, oldDefaults: defaults, oldDomain: domain)
    let report = migration.run()
    let settings = SettingsStore(url: home.settingsURL).settings
    check(report.settingsMoved && settings.engine == "deepseek" && settings.muted
          && settings.voices == ["cloud": "ICL_voice", "deepseek": "tide"], "settings moved (\(settings))")
    check(report.logMoved && ((try? String(contentsOf: home.speechLogURL, encoding: .utf8)) ?? "").contains("old line"),
          "log moved")
    check(defaults.persistentDomain(forName: domain)?.isEmpty ?? true, "old preferences domain removed")
    for path in ["Logs/Sonic Boom", "Application Support/Sonic Boom", "Caches/local.sonic-boom.app",
                 "HTTPStorages/local.sonic-boom.app", "Preferences/\(domain).plist"] {
        check(!fm.fileExists(atPath: library.appendingPathComponent(path).path), "removed \(path)")
    }
    for path in ["Logs/Other App", "Caches/other.app", "Preferences/other.app.plist"] {
        check(fm.fileExists(atPath: library.appendingPathComponent(path).path), "kept unrelated \(path)")
    }
    check(perms(home.root) == 0o700 && perms(home.speechLogURL) == 0o600, "new files private")

    // Second run: nothing to do, nothing overwritten.
    SettingsStore(url: home.settingsURL).update { $0.engine = "say" }
    defaults.setPersistentDomain(["engine": "cloud"], forName: domain) // e.g. an old build ran again
    let again = migration.run()
    check(!again.settingsMoved && !again.logMoved, "second run moves nothing")
    check(SettingsStore(url: home.settingsURL).settings.engine == "say", "existing settings.json not overwritten")
    check(defaults.persistentDomain(forName: domain)?.isEmpty ?? true, "stray old preferences still cleared")
    try? fm.removeItem(at: root)
}

// MARK: Sessions (0.12.0)

func testSessions() {
    section("Sessions")
    check(SessionID.cleaned("Ab_9-z") == "ab_9-z" && SessionID.cleaned(String(repeating: "a", count: 64)) != nil, "a valid ID, in lowercase")
    let bad = ["", " ", "../x", "a/b", "a.b", ".", "a b", "a\n", "é", "ａ", "a\0", String(repeating: "a", count: 65)]
    check(bad.allSatisfy { SessionID.cleaned($0) == nil }, "anything else is refused")

    let p = { (args: [String], env: [String: String]) in try? BoomCLI.parse(args, environment: env) }
    check(p(["--session", "AB", "hi"], ["BOOM_SESSION": "c"]).map { $0.session == "ab" && $0.sessionFlag } == true, "--session wins over BOOM_SESSION")
    check(p(["hi"], ["BOOM_SESSION": "C"]).map { $0.session == "c" && !$0.sessionFlag } == true, "BOOM_SESSION")
    check(p(["hi"], ["BOOM_SESSION": "../x"]).map { $0.session == nil } == true, "a wrong BOOM_SESSION is ignored")
    check(bad.allSatisfy { id in ["--mute", "--unmute", "--stop", "hi"].allSatisfy { p([$0, "--session", id], ["BOOM_SESSION": "c"]) == nil } },
          "a wrong --session is an error for every command")
    check(p(["--mute", "--session"], [:]) == nil, "--session needs a value")
    check(p(["--engines", "--json"], [:]) != nil && p(["--json", "--status"], [:]) != nil, "--json with --engines and --status")
    check([["--json"], ["--json", "hi"], ["--json", "--mute"], ["--json", "--dry-run", "hi"]].allSatisfy { p($0, [:]) == nil }, "and with nothing else")
    check([["--engines", "hi"], ["--engines", "--status"], ["--engines", "--update"], ["--engines", "--dry-run"]].allSatisfy { p($0, [:]) == nil }, "--engines stands alone")
    check(p(["--engines"], ["BOOM_TTS": "bogus"]) != nil, "--engines helps with a wrong BOOM_TTS")

    func find(_ from: String?, _ session: String?, _ env: [String: String] = [:]) -> Caller {
        Caller.find(from: from, session: session, environment: env, ancestors: [], folder: "/p") { _ in [] }
    }
    let claude = ["CLAUDE_CODE_SESSION_ID": "c1"]
    check(find("Jarvis", "a").key != find("Jarvis", "b").key, "one name, two sessions: two speakers")
    check(find("Jarvis", "a", claude).key == find("Ron", "a").key && find(nil, "a", ["CODEX_THREAD_ID": "t"]).key == find("Ron", "a").key,
          "one session is one speaker, whatever the name or agent")
    check(find("Jarvis", "a", claude).name == "Jarvis" && find(nil, "a", claude).name == "Claude Code" && find(nil, "a").name == nil,
          "shown by name, else the agent, else nothing; never the ID")
    check(find("Jarvis", "a").session == "a" && find("session:a", nil).session == nil && find("Jarvis", nil).session == nil, "a name can't pose as a session")

    let home = SonicBoomHome(root: tempFolder("sessions"))
    defer { try? FileManager.default.removeItem(at: home.root) }
    let muted = MutedSessions(home: home)
    check(muted.all.isEmpty && !muted.contains("a") && (try? muted.unmute("a")) != nil && !FileManager.default.fileExists(atPath: home.mutedURL.path),
          "nothing muted; looking and unmuting create nothing")
    check((try? muted.mute("a")) != nil && (try? muted.mute("a")) != nil && muted.contains("a") && !muted.contains("b"), "muting twice is fine")
    let lock = home.mutedURL.appendingPathComponent("a")
    check(perms(home.mutedURL) == 0o700 && perms(lock) == 0o600 && (try? Data(contentsOf: lock))?.isEmpty == true, "an empty, private file in a private folder")
    FileManager.default.createFile(atPath: home.mutedURL.appendingPathComponent(".DS_Store").path, contents: nil)
    try? muted.mute("b")
    check(muted.all.sorted() == ["a", "b"], "only sessions are counted")
    check((try? muted.unmute("a")) != nil && !muted.contains("a") && muted.contains("b"), "unmuting one leaves the other")
    try? muted.mute("c")
    check((try? muted.unmuteAll()) != nil && muted.all.isEmpty, "unmuting all")
    try? FileManager.default.removeItem(at: home.mutedURL)
    FileManager.default.createFile(atPath: home.mutedURL.path, contents: nil)
    check((try? muted.mute("d")) == nil && !muted.contains("d"), "a file in the folder's place is an error, not a silent success")
}

/// The real command against a stand-in app.
@MainActor
func testSessionCommands(binary: String) async {
    section("boom with sessions")
    let dir = URL(fileURLWithPath: "/tmp/boomse-\(getpid())")
    try? FileManager.default.removeItem(at: dir)
    defer { try? FileManager.default.removeItem(at: dir) }
    let got = Recorder()
    var speakResult = "accepted", stopWorks = true
    func makeServer() -> BoomServer {
        BoomServer(path: dir.appendingPathComponent("boom.sock").path) { request in
            got.add("\(request.cmd.rawValue)|\(request.speaker ?? "-")|\(request.from ?? "-")|\(request.text ?? "-")")
            switch request.cmd {
            case .speak: return BoomReply(ok: true, result: speakResult)
            case .stop: return stopWorks ? BoomReply(ok: true) : BoomReply(ok: false, error: "busy")
            case .status:
                return BoomReply(ok: true, muted: false, engine: "deepseek", voice: "tide", keys: ["deepseek": "saved"], speaking: 2,
                                 speakers: [.init(name: "jarvis \"J\"", session: "a1"), .init(name: "Claude Code", session: nil)], compact: false)
            default: return BoomReply(ok: true, muted: request.cmd == .mute)
            }
        }
    }
    var server = makeServer()
    do { try server.start() } catch { check(false, "server starts: \(error)"); return }
    let env = ["SONIC_BOOM_HOME": dir.path, "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
    func boom(_ args: [String], _ extra: [String: String] = [:], stdin: String? = nil) async -> (code: Int32, out: String, err: String) {
        let r = await runProcess(binary, ["--cli"] + args, env: env.merging(extra) { $1 }, stdin: stdin)
        return (r.0, r.1, r.2)
    }
    func json(_ text: String) -> NSDictionary? { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? NSDictionary }
    let locks = MutedSessions(home: SonicBoomHome(root: dir))
    let notice = "boom: This session is muted by the user. Nothing was spoken.\n"

    var r = await boom(["--from", "Jarvis", "hi"], ["BOOM_SESSION": "A1"])
    check(r.code == 0 && got.all.last == "speak|session:a1|Jarvis|hi", "the session decides who it is, the name is shown: \(got.all.last ?? "")")
    r = await boom(["--session", "a1", "hi"], ["BOOM_SESSION": "zz", "CLAUDE_CODE_SESSION_ID": "c"])
    check(got.all.last == "speak|session:a1|Claude Code|hi", "--session wins, and the agent is named")
    r = await boom(["hi"], ["BOOM_SESSION": "../x", "BOOM_FROM": "ron"])
    check(r.code == 0 && got.all.last == "speak|from:ron|ron|hi", "a wrong BOOM_SESSION changes nothing")

    // Muting.
    var sent = got.all.count
    for id in ["../x", "", String(repeating: "a", count: 65), "a b"] {
        for command in ["--mute", "--unmute", "--stop"] {
            r = await boom([command, "--session", id])
            check(r.code == 2 && r.err.contains("--session needs an ID"), "\(command) refuses the ID '\(id.prefix(8))'")
        }
    }
    check(got.all.count == sent && locks.all.isEmpty && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("x").path), "and nobody is muted or stopped")
    r = await boom(["--mute", "--session", "A1"])
    check(r.code == 0 && r.out.isEmpty && r.err.isEmpty && locks.all == ["a1"] && got.all.dropFirst(sent).elementsEqual(["stop|session:a1|-|-"]),
          "muting one session: its file, and only its speech stopped")
    sent = got.all.count
    for (args, extra) in [(["hi"], ["BOOM_SESSION": "a1"]), (["--session", "a1", "hi"], [:]), (["--from", "Other", "hi"], ["BOOM_SESSION": "A1"])] {
        r = await boom(args, extra)
        check(r.code == 3 && r.err == notice && r.out.isEmpty, "muted: code 3 and the message (\(args))")
    }
    r = await boom([], ["BOOM_SESSION": "a1"], stdin: "piped")
    check(r.code == 3 && r.err == notice && got.all.count == sent, "piped text too, and nothing was sent")
    check(!notice.contains("unmute"), "the message doesn't say how to unmute")
    r = await boom(["--from", "x", "hi"], ["BOOM_SESSION": "b2"])
    check(r.code == 0 && got.all.last == "speak|session:b2|x|hi", "another session still speaks")
    r = await boom(["hi"])
    check(r.code == 0, "and so does a caller without one")

    // Everyone's mute and a session's are separate.
    r = await boom(["--unmute"], ["BOOM_SESSION": "a1"])
    check(got.all.last == "unmute|-|-|-" && locks.all == ["a1"], "plain --unmute is for everyone and leaves the session muted")
    r = await boom(["--mute"], ["BOOM_SESSION": "b2"])
    check(got.all.last == "mute|-|-|-" && locks.all == ["a1"], "plain --mute is for everyone, whatever BOOM_SESSION says")
    r = await boom(["--stop"], ["BOOM_SESSION": "b2"])
    check(got.all.last == "stop|-|-|-", "plain --stop too")
    r = await boom(["--stop", "--session", "B2", "--from", "x"])
    check(r.code == 0 && got.all.last == "stop|session:b2|-|-", "--stop --session stops that session")
    r = await boom(["--stop", "--from", "Jarvis"], ["BOOM_SESSION": "b2"])
    check(got.all.last == "stop|from:jarvis|-|-", "--stop --from still goes by name")
    for args in [["--status"], ["--dry-run", "hi"], ["--version"], ["--help"], ["--stop"]] {
        r = await boom(args, ["BOOM_SESSION": "a1"])
        check(r.code == 0, "a muted session can still use \(args[0])")
        check(!r.out.contains("a1") && !r.err.contains("a1"), "and sees no ID")
    }
    sent = got.all.count
    r = await boom(["--unmute", "--session", "a1"])
    check(r.code == 0 && locks.all.isEmpty && got.all.count == sent, "unmuting one session needs no app")
    r = await boom(["--unmute", "--session", "a1"])
    check(r.code == 0, "twice is fine")
    r = await boom(["--from", "x", "hi"], ["BOOM_SESSION": "a1"])
    check(r.code == 0 && got.all.last == "speak|session:a1|x|hi", "it speaks again")
    stopWorks = false
    r = await boom(["--mute", "--session", "a1"])
    check(r.code == 1 && locks.all == ["a1"] && r.err.contains("is muted, but"), "speech that couldn't be stopped is reported; the session stays muted")
    stopWorks = true
    _ = await boom(["--unmute", "--session", "a1"])
    speakResult = "session-muted"
    r = await boom(["hi"], ["BOOM_SESSION": "a1"])
    check(r.code == 3 && r.err == notice, "muted while the message was on its way: the same answer")
    speakResult = "accepted"

    // Interactive: the lock is looked for before every line.
    var main: Int32 = -1, side: Int32 = -1
    if openpty(&main, &side, nil, nil, nil) == 0 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["--cli", "--session", "a1"]
        p.environment = env
        p.standardInput = FileHandle(fileDescriptor: side, closeOnDealloc: false)
        let err = Pipe()
        p.standardOutput = Pipe()
        p.standardError = err
        try? p.run()
        func type(_ text: String) async {
            _ = BoomSocket.writeAll(main, Data(text.utf8))
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        sent = got.all.count
        await type("one\n")
        try? locks.mute("a1")
        await type("two\n")
        try? locks.unmute("a1")
        await type("three\n")
        await type("\u{4}")
        await Task.detached { p.waitUntilExit() }.value
        let said = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        check(got.all.dropFirst(sent).map { $0.components(separatedBy: "|")[3] } == ["one", "three"] && said.contains(notice) && p.terminationStatus == 0,
              "typed lines: only the muted one is held back (\(got.all.dropFirst(sent)))")
        close(main); close(side)
    } else { check(false, "a terminal for the interactive test") }

    // Who is speaking, and the answers for programs.
    r = await boom(["--status"])
    check(r.out.contains("\nspeaking: 2 (jarvis \"J\", Claude Code)\n") && !r.out.contains("a1"), "--status names the speakers, without IDs")
    check(!r.out.contains("muted sessions"), "and says nothing about sessions while none is muted")
    try? locks.mute("a1"); try? locks.mute("b2")
    r = await boom(["--status"])
    check(r.out.contains("\nmuted sessions: 2\n"), "it says how many are muted")
    r = await boom(["--status", "--json"])
    check(r.code == 0 && json(r.out) == ["running": true, "engine": "deepseek", "voice": "tide", "muted": false, "mutedSessions": 2,
                                         "speakers": [["name": "jarvis \"J\"", "session": "a1"], ["name": "Claude Code"]]] as NSDictionary,
          "--status --json: \(r.out)")
    let engines = await boom(["--engines"]), list = await boom(["--engines", "--json"])
    let expected = EngineKind.allCases.map { ["id": $0.rawValue, "name": $0.label] }
    check(list.code == 0 && json(list.out) == ["engines": expected] as NSDictionary, "--engines --json matches the engines: \(list.out)")
    let rows = engines.out.split(separator: "\n").map(String.init)
    check(rows.count == expected.count && zip(rows, EngineKind.allCases).allSatisfy { $0.hasPrefix("\($1.rawValue) ") && $0.hasSuffix(" \($1.label)") }, "--engines, for people")

    // Without the app.
    server.stop()
    r = await boom(["--status", "--json"])
    check(r.code == 0 && r.out == "{\"running\":false}\n" && r.err.isEmpty, "the app isn't running: \(r.out)")
    r = await boom(["hi"], ["BOOM_SESSION": "a1"])
    check(r.code == 3 && r.err == notice, "still muted with the app closed")
    r = await boom(["--mute", "--session", "c3"])
    check(r.code == 0 && locks.contains("c3") && r.err.isEmpty, "muting works with the app closed")
    r = await boom(["--unmute", "--session", "c3"])
    check(r.code == 0 && !locks.contains("c3"), "and unmuting")
    r = await boom(["--engines", "--json"])
    check(r.code == 0 && r.out == list.out, "the engines too")
    server = makeServer()
    try? server.start()
    sent = got.all.count
    r = await boom(["hi"], ["BOOM_SESSION": "a1"])
    check(r.code == 3 && got.all.count == sent, "and after a restart")
    server.stop()
}

@main
struct EngineTests {
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        // Fail loudly (not silently die) if a socket write ever raises SIGPIPE.
        signal(SIGPIPE) { _ in
            let m = "  FAIL SIGPIPE raised\n"
            write(1, m, m.utf8.count)
            exit(1)
        }
        let binary = CommandLine.arguments.dropFirst().first ?? ""
        testTextCleaner()
        testVolcFrames()
        testPCMConversion()
        testEngineFactory()
        testCLIParsing()
        testSayVoices()
        testCredentials()
        testHomeAndSettings()
        testLogRotation()
        testMigration()
        testDistribution()
        testReleaseUpdate(binary: binary)
        testReleaseNotes()
        await testUpdates()
        await testDoubaoEngine()
        await testDoubao3Engine()
        await testElevenLabsEngine()
        testVoiceNames()
        testKeyTests()
        await testDeepSeekEngine()
        await testController()
        await testSpeakTogether()
        testCaller()
        testSessions()
        if binary.isEmpty { print("(skipping socket tests: no binary given)") }
        else { await testSocketAndBinary(binary: binary); await testStopOneSpeaker(binary: binary); await testSessionCommands(binary: binary) }
        await testConnectionLimit()
        print(failures == 0 ? "PASS: \(checks) checks" : "FAILED: \(failures) of \(checks) checks")
        exit(failures == 0 ? 0 : 1)
    }
}
