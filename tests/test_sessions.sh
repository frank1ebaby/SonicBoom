#!/usr/bin/env bash
# Runs the real app in a throwaway home and calls it as several sessions (0.12.0): who interrupts
# whom, muting one session, the line in the window, and that an ID is never shown. Shows its window
# for a few seconds; needs a logged-in desktop. Silent: the messages it speaks are pauses.
# SESSION_PICTURES=<folder> saves how the window looks.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d /tmp/boom-sess.XXXXXX)"   # short: a socket path has a length limit
trap 'rm -rf "$OUT"' EXIT

APP="$OUT/Sessions Test.app"
mkdir -p "$APP/Contents/MacOS" "$OUT/src" "$OUT/home"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier test.sonic-boom.sessions' "$APP/Contents/Info.plist"
cp "$ROOT"/app/*.swift "$ROOT"/app/Speech/*.swift "$OUT/src/"
sed -i '' 's/^@main$//' "$OUT/src/SonicBoom.swift"   # the test below is the entry instead

cat > "$OUT/src/SessionsTest.swift" <<'SWIFT'
import AppKit
import SwiftUI

@main
enum SessionsTest {
    @MainActor static var failed = 0
    @MainActor static var passed = 0

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        if CommandLine.arguments.dropFirst().first == "--cli" { exit(BoomCLI.run(Array(CommandLine.arguments.dropFirst()))) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 50) { print("FAIL timed out"); exit(1) }
        Task { @MainActor in await run() }
        SonicBoomApp.main()
    }

    @MainActor static func check(_ ok: Bool, _ what: String) {
        if ok { passed += 1; print("ok   \(what)") } else { failed += 1; print("FAIL \(what)") }
    }
    /// Waits up to 5 s for something to become true.
    @MainActor static func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<50 { if condition() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
        return condition()
    }
    @MainActor static var window: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && $0.title == "Sonic Boom" }
    }
    /// The real command, in its own process.
    static func boom(_ args: [String], session: String? = nil) async -> (code: Int32, out: String, err: String) {
        await Task.detached {
            let p = Process()
            p.executableURL = Bundle.main.executableURL
            p.arguments = ["--cli"] + args
            var env = ProcessInfo.processInfo.environment
            env["BOOM_SESSION"] = session
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice
            try? p.run()
            let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
        }.value
    }
    /// Everything in the app's windows, read the way an agent or VoiceOver does. Reading one's own
    /// app needs no permission.
    @MainActor static func elements() -> [AXUIElement] {
        let app = AXUIElementCreateApplication(getpid())
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        var found: [AXUIElement] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard depth < 40 else { return }
            found.append(element)
            for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth + 1) }
        }
        for window in value(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] { walk(window, 0) }
        return found
    }
    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    @MainActor static func texts() -> [String] {
        elements().flatMap { element in
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { value(element, $0) as? String }
        }
    }
    @MainActor static func press(_ name: String) -> Bool {
        elements().contains {
            value($0, kAXRoleAttribute) as? String == kAXButtonRole && value($0, kAXDescriptionAttribute) as? String == name
                && AXUIElementPerformAction($0, kAXPressAction as CFString) == .success
        }
    }
    @MainActor static func picture(_ name: String) async {
        guard let folder = ProcessInfo.processInfo.environment["SESSION_PICTURES"], let view = window?.contentView else { return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }

    @MainActor static func run() async {
        let model = BoomModel.shared
        let pause = "[[slnc 30000]]"
        let locks = MutedSessions(home: model.home)
        // The second start, with a session muted before it.
        if ProcessInfo.processInfo.environment["SECOND_START"] == "1" {
            _ = await wait { window != nil }
            await model.waitUntilReady()
            check(model.mutedSessionCount == 1 && texts().contains("1 session muted"), "after a restart the session is still muted, and the window says so")
            let r = await boom(["--tts", "say", pause], session: "sess-one")
            check(r.code == 3 && !model.isSpeaking, "and it stays silent")
            return finish()
        }
        _ = await wait { window != nil }
        await model.waitUntilReady()
        model.engine = .say
        model.voice = ""
        func names() -> [String] { model.speaking.map(\.speakerName) }

        check(model.mutedSessionCount == 0 && !texts().contains("Unmute All"), "no sessions muted: no line")
        check(!FileManager.default.fileExists(atPath: model.home.mutedURL.path), "and no folder for them")
        await picture("without")

        // Who interrupts whom.
        _ = await boom(["--from", "jarvis", pause], session: "sess-one")
        _ = await boom(["--from", "jarvis", pause], session: "sess-two")
        check(names() == ["jarvis", "jarvis"], "two sessions with one name speak together (\(names()))")
        _ = await boom(["--from", "friday", pause], session: "SESS-ONE")
        check(names() == ["jarvis", "friday"] && model.lines.filter { $0.status == .interrupted }.count == 1,
              "one session interrupts itself, also under another name (\(names()))")
        var r = await boom(["--status"])
        check(r.out.contains("speaking: 2 (jarvis, friday)\n"), "--status names them")
        r = await boom(["--status", "--json"])
        let status = (try? JSONSerialization.jsonObject(with: Data(r.out.utf8))) as? [String: Any]
        check(status?["speakers"] as? [[String: String]] == [["name": "jarvis", "session": "sess-two"], ["name": "friday", "session": "sess-one"]]
                && status?["engine"] as? String == "say" && status?["muted"] as? Bool == false && status?["mutedSessions"] as? Int == 0,
              "--status --json has their IDs: \(r.out)")
        check(!r.out.contains("slnc"), "never what is being said")
        check(texts().contains { $0.contains("boom · jarvis") } && !texts().contains { $0.lowercased().contains("sess-") }, "Recent has the names, and no ID is in the window")
        check(!"\(model.menuStatus)".lowercased().contains("sess-"), "or in the menu")

        // Stopping one.
        _ = await boom(["--stop", "--session", "sess-two"])
        check(await wait { names() == ["friday"] }, "--stop --session stops only that one (\(names()))")
        _ = await boom(["--stop", "--from", "Friday"])
        check(await wait { !model.isSpeaking }, "--stop --from finds a session by its name")

        // Muting one, with the window open.
        _ = await boom(["--from", "jarvis", pause], session: "sess-one")
        _ = await boom(["--from", "jarvis", pause], session: "sess-two")
        r = await boom(["--mute", "--session", "sess-one"])
        check(await wait { model.speaking.map(\.session) == ["sess-two"] }, "muting one stops it, not the other with its name")
        check(await wait { texts().contains("1 session muted") && texts().contains("Unmute All") }, "the line appears by itself")
        check(!model.muted, "Mute for everyone stays off")
        _ = await boom(["--mute", "--session", "sess-three"])
        check(await wait { texts().contains("2 sessions muted") }, "and counts them")
        check(!texts().contains { $0.lowercased().contains("sess-") }, "without IDs")
        await picture("muted")
        r = await boom(["--from", "someone else", pause], session: "sess-one")
        check(r.code == 3 && model.speaking.count == 1, "the muted one is silent, under any name")
        let late = await model.handle(BoomRequest(cmd: .speak, text: pause, engine: "say", voice: "", speaker: "session:sess-one", from: "jarvis"))
        check(late.result == "session-muted" && model.speaking.count == 1, "also a message already on its way when it was muted")
        r = await boom(["--status"])
        check(r.out.contains("muted sessions: 2\n") && r.out.contains("muted:  no\n"), "--status counts them")
        _ = await boom(["--mute"])
        check(model.muted && model.mutedSessionCount == 2, "Mute for everyone leaves them")
        await picture("all-muted")
        _ = await boom(["--unmute"])
        check(!model.muted && locks.all.count == 2, "and so does unmuting everyone")

        // Unmuting.
        _ = await boom(["--unmute", "--session", "sess-three"])
        check(await wait { texts().contains("1 session muted") }, "the line follows")
        check(press("Unmute All"), "Unmute All can be pressed")
        check(await wait { locks.all.isEmpty && !texts().contains("Unmute All") }, "it unmutes all, and the line goes")
        r = await boom(["--from", "jarvis", pause], session: "sess-one")
        check(r.code == 0 && model.speaking.map(\.session) == ["sess-one"], "the first one speaks again")

        // The folder can go and come back.
        try? FileManager.default.removeItem(at: model.home.mutedURL)
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = await boom(["--mute", "--session", "sess-one"])
        check(await wait { texts().contains("1 session muted") }, "the line still works after the folder was deleted")
        let before = cpuSeconds()
        model.controller.stop()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        check(cpuSeconds() - before < 0.1, "watching costs nothing (\(String(format: "%.3f", cpuSeconds() - before)) s in 2 s)")
        finish()
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    @MainActor static func finish() {
        print("\(passed) passed, \(failed) failed")
        BoomModel.shared.shutdown()
        exit(failed == 0 ? 0 : 1)
    }
}
SWIFT
swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" "$OUT"/src/*.swift -o "$APP/Contents/MacOS/SonicBoom"
codesign --force -s - "$APP" 2>/dev/null   # its ID was changed above; unsigned, it may open no window
status=0
for second in 0 1; do
    SECOND_START=$second SONIC_BOOM_HOME="$OUT/home" SONIC_BOOM_NO_UPDATE_CHECK=1 "$APP/Contents/MacOS/SonicBoom" | tee "$OUT/log" || status=$?
    grep -q ' passed, ' "$OUT/log" || { echo "FAIL the app quit before the checks were done"; exit 1; }
done
exit "$status"
