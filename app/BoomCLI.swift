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
      --mute           mute Sonic Boom (stops everyone)
      --unmute         unmute Sonic Boom
      --stop           stop everyone who is speaking. With --from <name>, stop only
                       that speaker (BOOM_FROM doesn't count here).
      --status         show engine, voice, mute, compact mode, where each key comes from
                       and the voices saved in Settings ▸ Voices
      --dry-run        print the engine, voice, caller and cleaned text; speak nothing
      --version        show the Sonic Boom version
      --update         install the latest Sonic Boom release (keeps settings and keys)
      -h, --help       show this help

    Several agents can speak at once (up to \(SpeechController.maxTogether)). A new message interrupts only the
    same agent's older one. If a cloud voice fails or goes quiet for 5 seconds, the
    message is spoken with the macOS built-in voice instead.
    Exit codes: 0 ok · 1 error · 2 usage · 3 muted
    """

    struct Options: Equatable {
        var engine: String?
        var voice: String?
        var from: String?
        /// `from` was given with `--from`, not BOOM_FROM: only then does it narrow `--stop`.
        var fromFlag = false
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
        if let engine = options.engine, EngineKind(rawValue: engine) == nil {
            throw ParseError.message("unknown engine '\(engine)' (doubao, cloud, deepseek, elevenlabs, say)")
        }
        if options.update && (options.command != .speak || !options.words.isEmpty || options.dryRun) {
            throw ParseError.message("--update takes no text and no other command")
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

        if options.command != .speak {
            let only = options.command == .stop && options.fromFlag
                ? Caller.find(from: options.from, environment: env).key : nil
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
            print("from:   \(Caller.find(from: options.from, environment: env).name ?? "(this terminal or program)")")
            print("text:   \(cleaned.count > SpeechController.maxCharacters ? SpeechController.tooLongNotice : cleaned)")
            return Exit.ok.rawValue
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Exit.ok.rawValue }
        let caller = Caller.find(from: options.from, environment: env)
        return send(BoomRequest(cmd: .speak, text: text, engine: options.engine, voice: options.voice,
                                speaker: caller.key, from: caller.name), env: env)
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
            if reply.result == "busy" {
                return fail("\(SpeechController.maxTogether) others are already speaking; try again in a moment", .error)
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
            print("speaking: \(reply.speaking ?? 0)")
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
