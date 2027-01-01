#!/usr/bin/env bash
# Runs the real app in a throwaway home (its own settings, socket and Keychain entry) and checks that
# closing the window keeps it running in the menu bar, that the window comes back, and that the menu
# bar icon and its menu follow what the app is doing (0.11.0). Shows its window for a few seconds;
# needs a logged-in desktop. Silent: the one message it speaks is a pause.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d /tmp/boom-menu.XXXXXX)"   # short: a socket path has a length limit
trap 'rm -rf "$OUT"' EXIT

APP="$OUT/Menu Bar Test.app"
mkdir -p "$APP/Contents/MacOS" "$OUT/src" "$OUT/home"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier test.sonic-boom.menu-bar' "$APP/Contents/Info.plist"
cp "$ROOT"/app/*.swift "$ROOT"/app/Speech/*.swift "$OUT/src/"
sed -i '' 's/^@main$//' "$OUT/src/SonicBoom.swift"   # the test below is the entry instead

cat > "$OUT/src/MenuBarTest.swift" <<'SWIFT'
import AppKit
import SwiftUI

@main
enum MenuBarTest {
    @MainActor static var failed = 0
    @MainActor static var passed = 0

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        DispatchQueue.main.asyncAfter(deadline: .now() + 55) { print("FAIL timed out"); exit(1) }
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
    @MainActor static func button() -> NSStatusBarButton? {
        func find(_ view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            return (view as? NSStatusBarButton) ?? view.subviews.lazy.compactMap { find($0) }.first
        }
        return NSApp.windows.lazy.compactMap { find($0.contentView?.superview ?? $0.contentView) }.first
    }
    @MainActor static var says: String { button()?.accessibilityLabel() ?? "no icon" }
    @MainActor static var window: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && $0.title == "Sonic Boom" }
    }

    @MainActor static func run() async {
        let model = BoomModel.shared
        _ = await wait { window != nil && button() != nil }
        await model.waitUntilReady()
        if ProcessInfo.processInfo.environment["SECOND_START"] == "1" {
            check(window != nil && model.isWindowShown, "the window opens again after a crash with only Settings open")
            return finish()
        }
        check(window != nil && model.isWindowShown, "the window opens at launch")
        check(says == "Sonic Boom, idle" && button()?.image?.isTemplate == true, "the menu bar icon is there, idle (\(says))")
        check(button()?.toolTip == nil, "no tooltip")
        guard let menu = button()?.menu ?? statusMenu() else { check(false, "the icon has a menu"); return finish() }
        func press(_ title: String) {
            if let item = menu.item(withTitle: title), let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        }
        func isOpen() -> Bool { menu.items[0].view?.window?.isVisible == true }
        /// Opens the real menu. Not from a task: the menu's own event loop would hold up every other one.
        func openMenu() async -> Bool {
            button()?.perform(#selector(NSButton.performClick(_:)), with: nil, afterDelay: 0)
            return await wait { isOpen() }
        }
        /// Clicks the right end of an entry's top row, where the Stop button and the Mute switch are.
        func click(_ title: String) async {
            guard let view = menu.item(withTitle: title)?.view, let window = view.window else { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            let fromTop: CGFloat = min(view.bounds.height / 2, 18)
            let point = view.convert(NSPoint(x: view.bounds.maxX - 34, y: view.isFlipped ? fromTop : view.bounds.maxY - fromTop), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
        }
        /// With MENU_PICTURES=<folder>, saves how the open menu looks.
        func picture(_ name: String) async {
            guard let folder = ProcessInfo.processInfo.environment["MENU_PICTURES"],
                  let view = menu.items[0].view?.window?.contentView else { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        }
        check(menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                == ["Status", "Mute", "Open Sonic Boom", "Settings…", "Quit"], "the menu's entries")
        let settings = menu.item(withTitle: "Settings…"), quit = menu.item(withTitle: "Quit")
        check(settings?.keyEquivalent == "," && quit?.keyEquivalent == "q"
                && settings?.keyEquivalentModifierMask == .command && quit?.keyEquivalentModifierMask == .command, "⌘, and ⌘Q are shown")
        if #available(macOS 27, *) {
            check(settings?.value(forKey: "preferredImageVisibility") as? Int == 2, "no gear beside Settings")
        }
        model.engine = .say
        model.voice = ""
        check(model.menuStatus == MenuStatus(title: "Engine Ready", details: ["macOS built-in voice"]), "idle: Engine Ready (\(model.menuStatus))")
        let idleHeight = menu.items[0].view?.frame.height ?? 0

        // Closing the window.
        model.draft = "half a message"
        window?.performClose(nil)
        check(await wait { window == nil && !model.isWindowShown }, "the window closes")
        try? await Task.sleep(nanoseconds: 700_000_000)
        check(button() != nil, "the app is still running, with its icon")
        let status = await Task.detached { BoomCLI.run(["--status"]) }.value
        check(status == 0, "boom still gets an answer")

        // Mute and speech, with no window.
        check(await openMenu(), "the menu opens")
        await picture("idle")
        await click("Mute")
        check(await wait { model.muted && says == "Sonic Boom, muted" && model.menuStatus.title == "Muted" }, "it mutes (\(says))")
        await picture("muted")
        await click("Mute")
        check(await wait { !model.muted && says == "Sonic Boom, idle" }, "and unmutes")
        check(isOpen(), "the menu stays open for it")
        menu.cancelTracking()
        check(await wait { !isOpen() }, "the menu closes")
        check(model.speak("[[slnc 20000]]") == "accepted", "a message plays with no window")
        check(await wait { says == "Sonic Boom, speaking" }, "the icon says so (\(says))")
        // What the animation shows at different moments.
        var frames = Set<ObjectIdentifier>()
        for _ in 0..<12 {
            if let shown = button()?.layer?.mask?.presentation()?.contents { frames.insert(ObjectIdentifier(shown as AnyObject)) }
            try? await Task.sleep(nanoseconds: 70_000_000)
        }
        // The bars must be cut out of the bubble, not beside it: compare where macOS draws the image.
        if let button = button(), let mask = button.layer?.mask, let cell = button.cell as? NSButtonCell {
            let image = cell.imageRect(forBounds: button.bounds)
            check(abs(image.midX - mask.frame.midX) <= 0.5 && abs(image.midY - mask.frame.midY) <= 0.5
                    && image.size == mask.frame.size, "the bars line up with the bubble (\(image) and \(mask.frame))")
        }
        let before = cpuSeconds()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let used = (cpuSeconds() - before) / 2 * 100
        check(used < 5, "bouncing costs next to nothing (\(String(format: "%.1f", used))% of a core)")
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        check(reduced ? frames.isEmpty : frames.count > 4, "its bars \(reduced ? "stay still: Reduce Motion is on" : "bounce (\(frames.count) different pictures)")")
        check(model.menuStatus == MenuStatus(title: "Speaking", details: ["macOS built-in voice"]), "the menu: Speaking (\(model.menuStatus))")
        _ = await openMenu()
        await picture("speaking")
        await click("Status")
        check(await wait { says == "Sonic Boom, idle" }, "Stop ends the message (\(says))")
        check(button()?.layer?.mask == nil, "and the bars rest")

        // Agents, one and then five at once.
        func agent(_ name: String) async {
            _ = await model.handle(BoomRequest(cmd: .speak, text: "[[slnc 20000]]", engine: "say", voice: "",
                                               speaker: "from:\(name.lowercased())", from: name))
        }
        await agent("Claude Code")
        check(model.menuStatus.details == ["macOS built-in voice", "boom · Claude Code"], "the menu names the agent (\(model.menuStatus.details))")
        await picture("agent")
        for name in ["Codex", "Jarvis", "Friday", "Ron"] { await agent(name) }
        let several = model.menuStatus
        check(several.title == "5 speaking at once" && several.speakers.map(\.name) == ["Jarvis", "Friday", "Ron"]
                && several.moreSpeakers == 2, "several agents: the newest three, and how many more (\(several.speakers.map(\.name)))")
        check(await wait { (menu.items[0].view?.frame.height ?? 0) > idleHeight + 60 }, "the open menu makes room for them")
        await picture("several")
        await click("Status")
        check(await wait { !model.isSpeaking && menu.items[0].view?.frame.height == idleHeight }, "one Stop ends them all, and the menu shrinks back")
        menu.cancelTracking()
        _ = await wait { !isOpen() }

        // Bringing the window back.
        press("Open Sonic Boom")
        check(await wait { window != nil && model.isWindowShown }, "Open Sonic Boom brings the window back")
        check(model.draft == "half a message", "with the text that was in it")
        window?.performClose(nil)
        _ = await wait { window == nil }
        check(NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false) != nil, "a Dock click is handled")
        check(await wait { window != nil && model.isWindowShown }, "and brings the window back")
        check(NSApp.windows.filter { $0.isVisible && $0.title == "Sonic Boom" }.count == 1, "only one window")
        window?.miniaturize(nil)
        _ = await wait { !model.isWindowShown }
        press("Open Sonic Boom")
        check(await wait { model.isWindowShown }, "a minimized window comes back too")

        // The compact window keeps its size through a close.
        model.compact = true
        _ = await wait { (window?.frame.width ?? 999) < 450 }
        try? await Task.sleep(nanoseconds: 700_000_000)
        let compact = window?.frame.size
        window?.performClose(nil)
        _ = await wait { window == nil }
        press("Open Sonic Boom")
        _ = await wait { window != nil }
        try? await Task.sleep(nanoseconds: 700_000_000)
        check(window?.frame.size == compact && window?.level == .floating, "the compact window comes back compact and on top")
        window?.performClose(nil)
        _ = await wait { window == nil }
        press("Settings…")
        check(await wait { NSApp.windows.contains { $0.isVisible && $0.title == "Settings" } }, "Settings opens without the window")
        try? await Task.sleep(nanoseconds: 6_000_000_000)   // macOS saves which windows are open
        finish()
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    /// The menu, when the button doesn't carry it itself.
    @MainActor static func statusMenu() -> NSMenu? {
        func find(_ value: Any, _ depth: Int) -> NSMenu? {
            for child in Mirror(reflecting: value).children {
                if let item = child.value as? NSStatusItem { return item.menu }
                if depth > 0, let menu = find(child.value, depth - 1) { return menu }
            }
            return nil
        }
        return AppDelegate.shared.flatMap { find($0, 3) }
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
# The first run ends like a crash, with only Settings open; up to 0.11.0 the next start had no window.
for second in 0 1; do
    SECOND_START=$second SONIC_BOOM_HOME="$OUT/home" SONIC_BOOM_NO_UPDATE_CHECK=1 "$APP/Contents/MacOS/SonicBoom" | tee "$OUT/log" || status=$?
    # An app that quits when its window closes ends cleanly, but never gets to the summary.
    grep -q ' passed, ' "$OUT/log" || { echo "FAIL the app quit before the checks were done"; exit 1; }
done
exit "$status"
