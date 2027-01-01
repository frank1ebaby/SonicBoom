// `boom`: the command-line side of Sonic Boom. The same executable as the app, started as `boom`
// (a symlink) or with `--cli`. It hands text to the running app, opening it in the background if
// needed, so the window and the terminal share one app and one mute switch.

import Foundation

enum BoomCLI {
    enum Exit: Int32 { case ok = 0, error = 1, usage = 2, muted = 3 }

    static let usage = """
    Usage: boom [options] [text...]

    Speak text out loud through the Sonic Boom app.

      boom "text"          speak the arguments
      echo text | boom     speak stdin as one message
      boom                 interactive: each line you type is spoken (Ctrl-D to quit)

    Options:
      --tts <engine>   doubao (Doubao, 3.0 voices) · cloud (Doubao (legacy),
                       older 2.0 and 1.0 voices) · deepseek (DeepSeek) · elevenlabs
                       (ElevenLabs) · say (macOS built-in voice)
                       Default: BOOM_TTS, else the engine chosen in the app window.
      --tone <voice>   a voice ID, or the name of a voice in Settings ▸ Voices
                       (e.g. Bella): a 3.0 voice for doubao, a 2.0 or 1.0 voice for
                       cloud, stella/tide for deepseek, an ElevenLabs voice ID for
                       elevenlabs, a macOS voice name for say. --voice is the same option.
                       Default: BOOM_TONE, else the voice set in the app window.
      --from <name>    who is speaking, e.g. --from jarvis. Only needed if Sonic Boom
                       mixes up two agents. Default: BOOM_FROM, else found out by itself.
      --session <id>   an ID for programs that run several agents: whoever has the same
                       ID is one speaker, whatever its name. \(SessionID.rule).
                       Never shown. Default: BOOM_SESSION.
      --mute           mute Sonic Boom (stops everyone). With --session <id>, mute only
                       that session, until it's unmuted; works without the app.
      --unmute         unmute Sonic Boom. With --session <id>, only that session
      --stop           stop everyone who is speaking. With --from <name> or
                       --session <id>, stop only that speaker (BOOM_FROM and
                       BOOM_SESSION don't count for these three).
      --status         show engine, voice, mute, who is speaking, compact mode, where each
                       key comes from and the voices saved in Settings ▸ Voices
      --engines        list the engines for --tts; works without the app
      --json           with --engines or --status: print JSON, for programs. --status
                       then doesn't open the app
      --dry-run        print the engine, voice, caller and cleaned text; speak nothing
      --version        show the Sonic Boom version
      --update         install the latest Sonic Boom release (keeps settings and keys)
      -h, --help       show this help

    Several agents can speak at once (up to \(SpeakingLimits.mostTogether)). A new message interrupts only the
    same agent's older one. If a cloud voice fails or goes quiet for 5 seconds, the
    message is spoken with the macOS built-in voice instead. Settings ▸ General can
    change both, and the longest message that's read (\(SpeakingLimits.standardLength) characters).
    Exit codes: 0 ok · 1 error · 2 usage · 3 muted
    """

    struct Options: Equatable {
        var engine: String?
        var voice: String?
        var from: String?
        /// `from` was given with `--from`, not BOOM_FROM: only then does it narrow `--stop`.
        var fromFlag = false
        /// A valid session ID, and whether it was given with `--session`: only then does it narrow
        /// `--mute`, `--unmute` and `--stop` (0.12.0).
        var session: String?
        var sessionFlag = false
        var engines = false
        var json = false
        var command: BoomRequest.Command = .speak
        var dryRun = false
        var help = false
        var version = false
        var update = false
        var words: [String] = []
    }

    enum ParseError: Error, Equatable { case message(String) }

    static func parse(_ args: [String], environment env: [String: String]) throws -> Options {
        var options = Options()
        options.engine = env["BOOM_TTS"].flatMap { $0.isEmpty ? nil : $0 }
        options.voice = env["BOOM_TONE"].flatMap { $0.isEmpty ? nil : $0 }
        options.from = env["BOOM_FROM"].flatMap { $0.isEmpty ? nil : $0 }
        options.session = env["BOOM_SESSION"].flatMap(SessionID.cleaned)
        var i = 0
        var onlyWords = false
        func value(_ flag: String) throws -> String {
            guard i + 1 < args.count else { throw ParseError.message("\(flag) needs a value") }
            i += 1
            return args[i]
        }
        func setCommand(_ command: BoomRequest.Command) throws {
            guard options.command == .speak || options.command == command else {
                throw ParseError.message("use only one of --mute, --unmute, --stop, --status")
            }
            options.command = command
        }
        while i < args.count {
            let arg = args[i]
            if onlyWords { options.words.append(arg); i += 1; continue }
            switch arg {
            case "--tts": options.engine = try value(arg)
            case "--tone", "--voice": options.voice = try value(arg)
            case "--from":
                options.from = try value(arg)
                options.fromFlag = true
            case "--session":
                // Never ignored: a script's mistake must not mute or stop everyone.
                guard let id = SessionID.cleaned(try value(arg)) else {
                    throw ParseError.message("--session needs an ID of \(SessionID.rule)")
                }
                options.session = id
                options.sessionFlag = true
            case "--engines": options.engines = true
            case "--json": options.json = true
            case "--mute": try setCommand(.mute)
            case "--unmute": try setCommand(.unmute)
            case "--stop": try setCommand(.stop)
            case "--status": try setCommand(.status)
            case "--dry-run": options.dryRun = true
            case "-h", "--help": options.help = true
            case "--version": options.version = true
            case "--update": options.update = true
            case "--cli": break
            case "--": onlyWords = true
            default:
                if arg.hasPrefix("-") && arg.count > 1 { throw ParseError.message("unknown option \(arg)") }
                options.words.append(arg)
            }
            i += 1
        }
        if !options.engines, let engine = options.engine, EngineKind(rawValue: engine) == nil {
            throw ParseError.message("unknown engine '\(engine)' (doubao, cloud, deepseek, elevenlabs, say)")
        }
        if options.update && (options.command != .speak || !options.words.isEmpty || options.dryRun) {
            throw ParseError.message("--update takes no text and no other command")
        }
        if options.engines && (options.command != .speak || !options.words.isEmpty || options.dryRun || options.update) {
            throw ParseError.message("--engines takes no text and no other command")
        }
        if options.json && !options.engines && options.command != .status {
            throw ParseError.message("--json only works with --engines and --status")
        }
        // A script passing an empty name by mistake must not silence everyone.
        if options.command == .stop, options.fromFlag, VoiceNames.cleaned(options.from ?? "") == nil {
            throw ParseError.message("--from needs a name")
        }
        if options.command != .speak && !options.words.isEmpty {
            throw ParseError.message("--\(options.command.rawValue) takes no text")
        }
        return options
    }

    static func run(_ args: [String]) -> Int32 {
        let env = ProcessInfo.processInfo.environment
        let options: Options
        do { options = try parse(args, environment: env) } catch ParseError.message(let message) {
            return fail(message, .usage)
        } catch { return fail("\(error)", .usage) }
        if options.help {
            print(usage)
            return Exit.ok.rawValue
        }
        if options.version {
            guard let version = appVersion() else { return fail("couldn't find the Sonic Boom app to read its version", .error) }
            print("Sonic Boom \(version)")
            return Exit.ok.rawValue
        }
        if options.update { return BoomUpdate.run(environment: env) }

        if options.engines { return listEngines(json: options.json) }
        if options.command == .status, options.json { return statusJSON(env: env) }
        let session = options.sessionFlag ? options.session : nil
        if let session, options.command == .mute || options.command == .unmute {
            return setMuted(session, options.command == .mute, env: env)
        }

        if options.command != .speak {
            let only = options.command == .stop && (options.fromFlag || session != nil)
                ? Caller.find(from: options.from, session: session, environment: env).key : nil
            return send(BoomRequest(cmd: options.command, speaker: only), env: env)
        }

        if !options.words.isEmpty {
            return speak(options.words.joined(separator: " "), options, env: env)
        }
        if isatty(STDIN_FILENO) == 0 {
            let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            return speak(input, options, env: env)
        }
        // Interactive: every line is its own message.
        var last = Exit.ok.rawValue
        while true {
            FileHandle.standardError.write(Data("boom> ".utf8))
            guard let line = readLine() else { break }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            last = speak(line, options, env: env)
        }
        FileHandle.standardError.write(Data("\n".utf8))
        return last
    }

    private static func speak(_ text: String, _ options: Options, env: [String: String]) -> Int32 {
        if options.dryRun {
            let cleaned = TextCleaner.clean(text)
            print("engine: \(options.engine ?? "(app setting)")")
            print("voice:  \(options.voice ?? "(app setting)")")
            print("from:   \(Caller.find(from: options.from, session: options.session, environment: env).name ?? "(this terminal or program)")")
            let limit = Settings.saved(at: SonicBoomHome(environment: env).settingsURL).maxCharacters
            print("text:   \(cleaned.count > limit ? SpeechController.tooLongNotice : cleaned)")
            return Exit.ok.rawValue
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Exit.ok.rawValue }
        // Before anything else: a muted session doesn't even open the app (0.12.0).
        if let session = options.session, mutedSessions(env).contains(session) { return fail(MutedSessions.message, .muted) }
        let caller = Caller.find(from: options.from, session: options.session, environment: env)
        return send(BoomRequest(cmd: .speak, text: text, engine: options.engine, voice: options.voice,
                                speaker: caller.key, from: caller.name), env: env)
    }

    // MARK: Sessions, and answers for programs (0.12.0)

    private static func mutedSessions(_ env: [String: String]) -> MutedSessions {
        MutedSessions(home: SonicBoomHome(environment: env))
    }

    /// Mutes or unmutes one session: only its file, without the app. If the app is running, muting
    /// also stops what the session is saying.
    private static func setMuted(_ session: String, _ muted: Bool, env: [String: String]) -> Int32 {
        let sessions = mutedSessions(env)
        do { try muted ? sessions.mute(session) : sessions.unmute(session) } catch {
            return fail("couldn't \(muted ? "mute" : "unmute") the session: \(error)", .error)
        }
        guard muted else { return Exit.ok.rawValue }
        do {
            let reply = try BoomClient.send(BoomRequest(cmd: .stop, speaker: Caller.key(session: session)),
                                            path: BoomSocket.path(environment: env))
            guard reply.ok else { throw MutedSessions.Failure(description: reply.error ?? "request failed") }
        } catch BoomClient.Failure.notRunning {
            // Nothing to stop.
        } catch {
            return fail("the session is muted, but what it was saying may go on: \(error)", .error)
        }
        return Exit.ok.rawValue
    }

    private static func listEngines(json: Bool) -> Int32 {
        struct Engine: Encodable { let id, name: String }
        struct Engines: Encodable { let engines: [Engine] }
        if json { return printJSON(Engines(engines: EngineKind.allCases.map { Engine(id: $0.rawValue, name: $0.label) })) }
        let width = EngineKind.allCases.map(\.rawValue.count).max() ?? 0
        for engine in EngineKind.allCases {
            print(engine.rawValue.padding(toLength: width + 3, withPad: " ", startingAt: 0) + engine.label)
        }
        return Exit.ok.rawValue
    }

    /// Fields may be added later; these keep their meaning.
    private struct Status: Encodable {
        var running: Bool
        var engine: String?
        var voice: String?
        var muted: Bool?
        var mutedSessions: Int?
        var speakers: [BoomReply.Speaker]?
    }

    /// Unlike plain `--status`, it never opens the app.
    private static func statusJSON(env: [String: String]) -> Int32 {
        do {
            let reply = try BoomClient.send(BoomRequest(cmd: .status), path: BoomSocket.path(environment: env))
            guard reply.ok else { return fail(reply.error ?? "request failed", .error) }
            return printJSON(Status(running: true, engine: reply.engine, voice: reply.voice, muted: reply.muted,
                                    mutedSessions: mutedSessions(env).all.count, speakers: reply.speakers ?? []))
        } catch BoomClient.Failure.notRunning {
            return printJSON(Status(running: false))
        } catch {
            return fail("\(error)", .error)
        }
    }

    private static func printJSON(_ value: some Encodable) -> Int32 {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return fail("couldn't write the answer as JSON", .error) }
        print(String(decoding: data, as: UTF8.self))
        return Exit.ok.rawValue
    }

    private static func send(_ request: BoomRequest, env: [String: String]) -> Int32 {
        let reply: BoomReply
        do {
            // A custom home folder means a test setup: never launch the real app there.
            let launch: (() -> Void)? = env["SONIC_BOOM_HOME"] == nil ? launchApp : nil
            reply = try BoomClient.send(request, path: BoomSocket.path(environment: env), launch: launch)
        } catch {
            return fail("\(error)", .error)
        }
        guard reply.ok else { return fail(reply.error ?? "request failed", .error) }
        // A newer release, announced once per version (the app keeps track); stdout stays clean.
        if request.cmd != .status, let latest = reply.update {
            FileHandle.standardError.write(Data("boom: \(Updates.notice(latest, current: appVersion() ?? "?"))\n".utf8))
        }
        switch request.cmd {
        case .speak:
            if reply.result == "muted" { return fail("Sonic Boom is muted (boom --unmute)", .muted) }
            if reply.result == "session-muted" { return fail(MutedSessions.message, .muted) }
            if reply.result == "busy" {
                return fail("\(SpeakingLimits.full(reply.speaking ?? SpeakingLimits.mostTogether)); try again in a moment", .error)
            }
            if reply.result == "no-voice" {
                return fail("No voice ID set in Sonic Boom; pick one in the window or pass --tone", .error)
            }
        case .status:
            print("version: \(appVersion() ?? "unknown")")
            if let latest = reply.update { print("update: \(latest) available (boom --update)") }
            print("engine: \(reply.engine ?? "?")")
            let names = reply.voiceNames ?? [:]
            func shown(_ id: String, _ engine: String?) -> String {
                engine.flatMap { names[$0]?[id] }.map { "\($0) (\(id))" } ?? id
            }
            print("voice:  \(reply.voice.flatMap { $0.isEmpty ? nil : shown($0, reply.engine) } ?? "(default)")")
            print("muted:  \(reply.muted == true ? "yes" : "no")")
            let locks = mutedSessions(env).all.count
            if locks > 0 { print("muted sessions: \(locks)") }
            let speakers = reply.speakers ?? []
            print("speaking: \(reply.speaking ?? 0)\(speakers.isEmpty ? "" : " (\(speakers.map(\.name).joined(separator: ", ")))")")
            print("compact: \(reply.compact == true ? "yes (pinned on top)" : "no")")
            for engine in Credentials.cloudEngines {
                let source = reply.keys?[engine.rawValue].flatMap(KeySource.init(rawValue:)) ?? .none
                print("\(engine.rawValue) key: \(source.label)")
            }
            for engine in Credentials.cloudEngines {
                let saved = reply.savedVoices?[engine.rawValue] ?? []
                print("\(engine.rawValue) voices: \(saved.isEmpty ? "(none saved)" : saved.map { shown($0, engine.rawValue) }.joined(separator: ", "))")
            }
            if let model = reply.elevenLabsModel.flatMap(ElevenLabsModel.init(rawValue:)) {
                print("elevenlabs model: \(model.label) (\(model.rawValue))")
            }
        case .mute, .unmute, .stop:
            break
        }
        return Exit.ok.rawValue
    }

    /// Opens the app bundle this executable belongs to, in the background.
    private static func launchApp() {
        guard let bundle = appBundleURL() else { return }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", bundle.path]
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try? open.run()
        open.waitUntilExit()
    }

    /// The version in this app's Info.plist (CFBundleShortVersionString), the one source of truth.
    static func appVersion() -> String? {
        guard let bundle = appBundleURL() else { return nil }
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }

    /// …/Sonic Boom.app, found from the real path of this executable (boom is a symlink to it).
    static func appBundleURL() -> URL? {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let executable = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
        let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return bundle.pathExtension == "app" ? bundle : nil
    }

    private static func fail(_ message: String, _ code: Exit) -> Int32 {
        FileHandle.standardError.write(Data("boom: \(message)\n".utf8))
        return code.rawValue
    }
}
