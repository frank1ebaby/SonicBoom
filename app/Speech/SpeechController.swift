// The one player for everything the window and the `boom` CLI send. A new message cuts off the
// one still playing; mute stops speech and refuses new messages; if a cloud engine fails or goes
// quiet for 5 s, at any point, the whole message is spoken with macOS `say` instead.

import Foundation

enum LineStatus: Equatable, Sendable {
    case speaking, spoken, interrupted, muted
    case fellBack(String)
    case failed(String)

    var label: String {
        switch self {
        case .speaking: return "speaking…"
        case .spoken: return "spoken"
        case .interrupted: return "interrupted"
        case .muted: return "muted"
        case .fellBack: return "spoken (macOS built-in voice)"
        case .failed: return "failed"
        }
    }

    /// Fixed word for the speech log, kept stable when the on-screen label changes.
    var logWord: String {
        switch self {
        case .fellBack: return "spoken_(macOS_say)"
        default: return label.replacingOccurrences(of: " ", with: "_")
        }
    }

    var reason: String? {
        switch self {
        case .fellBack(let r), .failed(let r): return r
        default: return nil
        }
    }
}

enum SpeakReply: Equatable, Sendable {
    case accepted(UUID)
    case muted
    case empty
    /// `maxTogether` others are already speaking (0.10.0).
    case busy
}

@MainActor
final class SpeechController {
    /// The longest message read aloud, after clean-up; of a longer one only the notice is read.
    /// Chosen in Settings ▸ General (0.12.1), like the next two.
    var maxCharacters = SpeakingLimits.standardLength {
        didSet { maxAudioBytes = Self.audioCap(maxCharacters) }
    }
    nonisolated static let tooLongNotice = "This message is too long to read aloud."
    /// At most this many speakers at once, so a runaway script can't start dozens of voices (0.10.0).
    var maxTogether = SpeakingLimits.mostTogether
    /// Whether the macOS voice reads a message that a cloud voice couldn't.
    var cloudFallback = true

    /// The user's shell environment (credentials), loaded once by the app.
    var environment: [String: String] = [:]
    var onStatus: ((UUID, LineStatus) -> Void)?

    // Seams for tests: where audio goes, how engines are built, how `say` runs.
    var makeSink: @Sendable () throws -> AudioSink = { try PCMPlayer() }
    var makeEngine: (EngineKind, String, [String: String]) throws -> PCMEngine = EngineFactory.make
    var runSay: @Sendable (String, String) async throws -> Void = { try await SayRunner.speak($0, voice: $1) }
    /// The macOS voice a failed cloud message falls back to, for its text. The app answers with the
    /// voice chosen for the macOS engine, or a Chinese voice for Chinese text (0.9.1, R2-01): the
    /// system default voice read Chinese as silence. "" is the system default.
    var fallbackVoice: (String) -> String = { _ in "" }

    /// Seconds without new audio before a cloud engine is abandoned for macOS say.
    var audioTimeout: TimeInterval = 5

    /// Most audio one message may bring: 10 minutes of 24 kHz 16-bit mono PCM, about twice what
    /// 800 characters take at the slowest voice, and more if longer messages are allowed. A server that sends more is cut off and the message
    /// falls back to macOS say, so a misbehaving engine can't fill memory (security checklist 5.2).
    nonisolated static let defaultMaxAudioBytes = 10 * 60 * 24_000 * 2
    /// Never more than an hour's worth (173 MB), whatever the length.
    nonisolated static func audioCap(_ characters: Int) -> Int {
        min(defaultMaxAudioBytes / SpeakingLimits.standardLength * max(characters, SpeakingLimits.standardLength),
            6 * defaultMaxAudioBytes)
    }
    var maxAudioBytes = SpeechController.defaultMaxAudioBytes

    let log: SpeechLog
    /// The app saves this in settings.json; the controller only enforces it.
    private(set) var muted: Bool

    /// One message being spoken.
    private struct Playing {
        let id: UUID
        let sink: LazySink
        let task: Task<Void, Never>
    }
    /// What each speaker is saying now: one message each, all heard together (0.10.0). A speaker is
    /// an agent, a terminal or the window (`Caller`); its new message cuts off only its own.
    private var playing: [String: Playing] = [:]

    init(log: SpeechLog = SpeechLog(), muted: Bool = false) {
        self.log = log
        self.muted = muted
    }

    func setMuted(_ value: Bool) {
        muted = value
        if value { stop() }
    }

    /// Stops everyone, right now, or only `speaker`; does nothing if they aren't speaking.
    func stop(only speaker: String? = nil) {
        if let speaker { return stop(speaker) }
        for speaker in Array(playing.keys) { stop(speaker) }
    }

    private func stop(_ speaker: String) {
        guard let message = playing.removeValue(forKey: speaker) else { return }
        message.sink.stop()
        message.task.cancel()
    }

    /// Starts speaking and returns at once; progress is reported through `onStatus`. Cuts off what
    /// `speaker` was still saying, and nobody else.
    @discardableResult
    func speak(_ text: String, engine: EngineKind, voice: String, speaker: String = Caller.window) -> SpeakReply {
        if muted { return .muted }
        var cleaned = TextCleaner.clean(text)
        guard !cleaned.isEmpty else { return .empty }
        let tooLong = cleaned.count > maxCharacters
        if tooLong { cleaned = Self.tooLongNotice }
        guard playing[speaker] != nil || playing.count < maxTogether else { return .busy }

        stop(speaker)
        let id = UUID()
        let voice = voice.isEmpty ? engine.defaultVoice : voice
        let sink = LazySink(make: makeSink)
        onStatus?(id, .speaking)
        let together = playing.count + 1
        let task: Task<Void, Never> = Task { [weak self] in
            await self?.run(id: id, speaker: speaker, text: cleaned, engine: engine, voice: voice, sink: sink,
                            tooLong: tooLong, together: together)
        }
        playing[speaker] = Playing(id: id, sink: sink, task: task)
        return .accepted(id)
    }

    /// Waits for every message playing now to finish (tests).
    func waitForCurrent() async {
        for message in Array(playing.values) { await message.task.value }
    }

    private func run(id: UUID, speaker: String, text: String, engine kind: EngineKind, voice: String,
                     sink: LazySink, tooLong: Bool, together: Int) async {
        let started = Date()
        var fallbackAt: Date?
        var fellBackWith: String?
        func finish(_ status: LineStatus) {
            sink.stop()
            if playing[speaker]?.id == id { playing[speaker] = nil }
            let fields: KeyValuePairs<String, String> = ["engine": kind.rawValue, "voice": voice.isEmpty ? "default" : voice,
                      "chars": "\(text.count)", "result": status.logWord,
                      "first_audio": sink.firstAudio.map { String(format: "%.2fs", $0.timeIntervalSince(started)) } ?? "-",
                      "fallback_at": fallbackAt.map { String(format: "%.2fs", $0.timeIntervalSince(started)) } ?? "-",
                      "fallback_voice": fellBackWith.map { $0.isEmpty ? "default" : $0.replacingOccurrences(of: " ", with: "_") } ?? "-",
                      "total": String(format: "%.2fs", Date().timeIntervalSince(started)),
                      "too_long": tooLong ? "yes" : "no",
                      "together": "\(together)",
                      "reason": status.reason?.replacingOccurrences(of: " ", with: "_") ?? "-"]
            log.write(fields)
            onStatus?(id, status)
        }

        if kind == .say {
            do {
                try await runSay(text, voice)
                finish(Task.isCancelled ? .interrupted : .spoken)
            } catch {
                finish(Task.isCancelled || error is CancellationError ? .interrupted : .failed("say failed"))
            }
            return
        }

        // Cloud engines: any failure, before or during the audio, switches to macOS say at once,
        // unless that's turned off.
        let engine: PCMEngine
        do {
            engine = try makeEngine(kind, voice, environment)
        } catch {
            guard cloudFallback else { return finish(.failed("\(error)")) }
            fallbackAt = Date()
            fellBackWith = fallbackVoice(text)
            await fallBack(text, voice: fellBackWith ?? "", sink: sink, because: "\(error)", finish: finish)
            return
        }
        do {
            try await synthesizeWatched(engine, text, sink: sink)
            if let failure = sink.failure { throw failure }
            await sink.finish()
            finish(Task.isCancelled ? .interrupted : .spoken)
        } catch {
            if Task.isCancelled {
                finish(.interrupted) // a new message, Stop or Mute: never a fallback
                return
            }
            let reason = (error as? SpeechError)?.description ?? "unexpected error"
            guard cloudFallback else { return finish(.failed(reason)) }
            fallbackAt = Date()
            fellBackWith = fallbackVoice(text)
            await fallBack(text, voice: fellBackWith ?? "", sink: sink, because: reason, finish: finish)
        }
    }

    /// Runs the engine, cancelling it if no new audio arrives for `audioTimeout` seconds (counted
    /// from the send, then from the latest chunk). A stall is reported as `SpeechError.stalled`.
    private func synthesizeWatched(_ engine: PCMEngine, _ text: String, sink: LazySink) async throws {
        let limit = audioTimeout
        let started = Date()
        let stalled = StallFlag()
        let overflowed = StallFlag()
        let budget = AudioBudget(limit: maxAudioBytes)
        let work = Task {
            try await engine.synthesize(text) { chunk in
                guard budget.take(chunk.count) else { overflowed.set(); return } // the watchdog cancels
                sink.enqueue(chunk)
            }
        }
        let watchdog = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if overflowed.isSet {
                    work.cancel()
                    return
                }
                if Date().timeIntervalSince(sink.lastAudio ?? started) > limit {
                    stalled.set()
                    work.cancel()
                    return
                }
            }
        }
        defer { watchdog.cancel() }
        func stallError() -> SpeechError {
            .stalled(String(format: sink.started ? "no audio for %g s" : "no audio after %g s", limit))
        }
        do {
            try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        } catch {
            if overflowed.isSet && !Task.isCancelled { throw SpeechError.tooMuchAudio(maxAudioBytes) }
            if stalled.isSet && !Task.isCancelled { throw stallError() }
            throw error
        }
        if overflowed.isSet { throw SpeechError.tooMuchAudio(maxAudioBytes) }
        if stalled.isSet { throw stallError() }
    }

    /// Stops any cloud audio and speaks the whole message with a macOS voice.
    private func fallBack(_ text: String, voice: String, sink: LazySink, because reason: String,
                          finish: (LineStatus) -> Void) async {
        sink.stop()
        do {
            try await runSay(text, voice)
            finish(Task.isCancelled ? .interrupted : .fellBack(reason))
        } catch {
            finish(Task.isCancelled ? .interrupted : .failed(reason))
        }
    }
}

/// Counts the audio bytes of one message; `take` fails once the total would pass `limit`.
private final class AudioBudget: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var used = 0
    init(limit: Int) { self.limit = limit }
    func take(_ bytes: Int) -> Bool {
        lock.withLock {
            guard used + bytes <= limit else { return false }
            used += bytes
            return true
        }
    }
}

private final class StallFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

/// Creates the audio player only when the first chunk arrives, so failures before any audio never
/// open the audio device. Thread-safe: chunks arrive off the main thread.
final class LazySink: @unchecked Sendable {
    private let make: @Sendable () throws -> AudioSink
    private let lock = NSLock()
    private var sink: AudioSink?
    private var stopped = false
    private var _firstAudio: Date?
    private var _lastAudio: Date?
    private(set) var failure: SpeechError?

    var firstAudio: Date? { lock.withLock { _firstAudio } }
    var lastAudio: Date? { lock.withLock { _lastAudio } }

    init(make: @escaping @Sendable () throws -> AudioSink) { self.make = make }

    var started: Bool { lock.withLock { _firstAudio != nil } }

    func enqueue(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, failure == nil else { return }
        do {
            if sink == nil {
                sink = try make()
                _firstAudio = Date()
            }
            try sink?.enqueue(chunk)
            _lastAudio = Date()
        } catch {
            failure = error as? SpeechError ?? .playback("audio")
        }
    }

    func finish() async {
        let sink = lock.withLock { self.sink }
        await sink?.finish()
    }

    func stop() {
        lock.lock()
        stopped = true
        let sink = self.sink
        lock.unlock()
        sink?.stop()
    }
}

enum SayRunner {
    /// Speaks with macOS `/usr/bin/say`; cancelling the task stops it.
    static func speak(_ text: String, voice: String) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = (voice.isEmpty ? [] : ["-v", voice]) + ["--", text]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try await withTaskCancellationHandler {
            let status: Int32 = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: SpeechError.playback("say"))
                }
            }
            if Task.isCancelled { throw CancellationError() }
            if status != 0 { throw SpeechError.playback("say exit \(status)") }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

/// A voice `/usr/bin/say` can use.
struct SayVoice: Identifiable, Hashable, Sendable {
    let name: String
    let locale: String
    var id: String { name }
}

/// Installed say voices, grouped by locale for the window's menu.
struct SayVoiceSection: Identifiable, Sendable {
    let locale: String
    let title: String
    let voices: [SayVoice]
    var id: String { locale }
}

extension SayRunner {
    /// The macOS voice for a fallback: the one chosen for the macOS engine ("" = system default),
    /// unless the text has Chinese characters and that voice isn't Chinese; then an installed
    /// Chinese voice (zh_CN first). An English voice reads Chinese as silence (0.9.1, R2-01).
    static func fallbackVoice(for text: String, chosen: String, installed: [SayVoice]) -> String {
        let hasChinese = text.unicodeScalars.contains {
            (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
        }
        guard hasChinese else { return chosen }
        func isChinese(_ voice: SayVoice) -> Bool { voice.locale.hasPrefix("zh") }
        if !chosen.isEmpty,
           let listed = installed.first(where: { baseName($0.name) == baseName(chosen) }), isChinese(listed) {
            return chosen
        }
        let chinese = installed.filter(isChinese)
        return (chinese.first { $0.locale == "zh_CN" } ?? chinese.first)?.name ?? chosen
    }

    /// Lines look like `Albert              en_US    # Hello! My name is Albert.` The name may
    /// contain spaces and parentheses, so: text before "#", last word = locale, rest = name.
    /// `say -v ?` lists some voices twice (0.8.0, Mac mini run); each name is kept once.
    static func parseVoices(_ output: String) -> [SayVoice] {
        var seen = Set<String>()
        return parseVoiceLines(output).filter { seen.insert($0.name).inserted }
    }

    /// A voice's name without the language macOS may add in parentheses, which follows the system
    /// language: "Tingting (中文（中国大陆）)" and "Daniel (English (UK))" → "Tingting", "Daniel".
    static func baseName(_ name: String) -> String {
        guard name.hasSuffix(")") else { return name }
        var depth = 0
        var index = name.endIndex
        while index > name.startIndex {
            index = name.index(before: index)
            if name[index] == ")" { depth += 1 }
            if name[index] == "(" {
                depth -= 1
                if depth == 0 {
                    let base = name[..<index].trimmingCharacters(in: .whitespaces)
                    return base.isEmpty ? name : base
                }
            }
        }
        return name
    }

    private static func parseVoiceLines(_ output: String) -> [SayVoice] {
        output.split(separator: "\n").compactMap { line in
            guard let hash = line.firstIndex(of: "#") else { return nil }
            let left = line[..<hash].trimmingCharacters(in: .whitespaces)
            guard let split = left.lastIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
            let name = left[..<split].trimmingCharacters(in: .whitespaces)
            let locale = left[left.index(after: split)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !locale.isEmpty else { return nil }
            return SayVoice(name: name, locale: locale)
        }
    }

    /// Groups voices by locale. Sections for `preferredLanguages` (e.g. ["zh-Hans-CN", "en-CN"])
    /// come first in that order; the rest are sorted by their display title.
    static func sections(_ voices: [SayVoice], preferredLanguages: [String],
                         displayLocale: Locale = .current) -> [SayVoiceSection] {
        let grouped = Dictionary(grouping: voices, by: \.locale)
        let preferred = preferredLanguages.map { $0.split(separator: "-").first.map(String.init) ?? $0 }
        func rank(_ locale: String) -> Int {
            let language = String(locale.prefix { $0 != "_" })
            return preferred.firstIndex(of: language) ?? preferred.count
        }
        return grouped.map { locale, voices in
            SayVoiceSection(locale: locale,
                            title: displayLocale.localizedString(forIdentifier: locale) ?? locale,
                            voices: voices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
        .sorted { a, b in
            let (ra, rb) = (rank(a.locale), rank(b.locale))
            return ra != rb ? ra < rb : a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    /// Reads the installed voices from `say -v ?`. Blocking; call off the main thread.
    static func installedVoices() -> [SayVoice] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", "?"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parseVoices(String(decoding: data, as: UTF8.self))
    }
}
