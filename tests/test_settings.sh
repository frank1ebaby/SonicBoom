#!/usr/bin/env bash
# Runs the real app in a throwaway home and visits every Settings page (0.11.0): the window must keep
# one size, and each page must show its controls. Shows the window for a few seconds; needs a
# logged-in desktop. SETTINGS_PICTURES=<folder> saves how each page looks, light and dark.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d /tmp/boom-set.XXXXXX)"   # short: a socket path has a length limit
trap 'rm -rf "$OUT"' EXIT

APP="$OUT/Settings Test.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OUT/src" "$OUT/home"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/app/AppIcon.icns" "$APP/Contents/Resources/"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier test.sonic-boom.settings' "$APP/Contents/Info.plist"
cp "$ROOT"/app/*.swift "$ROOT"/app/Speech/*.swift "$OUT/src/"
sed -i '' 's/^@main$//' "$OUT/src/SonicBoom.swift"   # the test below is the entry instead

cat > "$OUT/src/SettingsTest.swift" <<'SWIFT'
import AppKit
import SwiftUI

@main
enum SettingsTest {
    @MainActor static var failed = 0
    @MainActor static var passed = 0

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timed out"); exit(1) }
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
    @MainActor static var window: NSWindow? { NSApp.windows.first { $0.isVisible && $0.title == "Settings" } }

    @MainActor static func picture(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SETTINGS_PICTURES"],
              let window, let capture = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        // As macOS really draws it, glass included. An app may capture its own windows. Looked up by
        // name: newer SDKs no longer offer it to Swift.
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let image = unsafeBitCast(capture, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }

    @MainActor static func run() async {
        let model = BoomModel.shared
        await model.waitUntilReady()
        _ = await wait { NSApp.windows.contains { $0.isVisible && $0.title == "Sonic Boom" } }
        // ⌘, itself, as people open it.
        func commandComma() {
            let menu = NSApp.mainMenu?.items.first?.submenu
            menu?.items.firstIndex { $0.keyEquivalent == "," }.map { menu?.performActionForItem(at: $0) }
        }
        NSApp.activate(ignoringOtherApps: true)
        commandComma()
        check(await wait { window != nil }, "Settings opens")
        check(SettingsTab.allCases.first == .general && model.settingsTab == .general, "on General, the first page")
        guard let first = window else { return finish() }
        try? await Task.sleep(nanoseconds: 500_000_000)
        let size = first.frame.size
        check(first.contentLayoutRect.size == SettingsView.size, "at its one size (\(size))")

        model.releaseNotes = [.init(version: "9.9.9", date: nil, notes: "### What's New\n\n- **A test note** for the picture.\n- Another one.\n\n### Fixes\n\n- And a fix that is long enough to need a second line in the card, to see how it wraps.")]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            for tab in SettingsTab.allCases {
                model.settingsTab = tab
                try? await Task.sleep(nanoseconds: 400_000_000)
                check(window === first && first.frame.size == size, "\(tab.title): same window, same size (\(first.frame.size))")
                picture("\(tab.rawValue)-\(appearance == .aqua ? "light" : "dark")")
            }
        }
        NSApp.appearance = nil

        // General (0.12.1): each choice works at once and is saved. The login item is a stand-in, so
        // this Mac's own list stays as it is.
        func saved() -> Settings { Settings.saved(at: model.home.settingsURL) }
        check(model.maxCharacters == 800 && model.maxTogether == 10 && model.cloudFallback, "General starts as it always was")
        model.maxCharacters = 3000; model.maxTogether = 1; model.cloudFallback = false
        check(model.controller.maxCharacters == 3000 && model.controller.maxTogether == 1 && !model.controller.cloudFallback, "the choices work at once")
        check(saved().maxCharacters == 3000 && saved().maxTogether == 1 && !saved().cloudFallback, "and are saved")
        model.typedLength = "12,000"
        check(model.maxCharacters == 12_000, "a typed length works at once")
        model.typedLength = ""
        check(model.maxCharacters == 12_000, "an empty field changes nothing")
        model.typedLength = nil
        model.settingsTab = .general
        try? await Task.sleep(nanoseconds: 400_000_000)
        picture("general-long")
        check(!model.speakingIsDefault, "not the defaults")
        model.restoreSpeakingDefaults()
        check(model.speakingIsDefault && saved().maxCharacters == 800 && saved().maxTogether == 10 && saved().cloudFallback, "Restore Defaults brings them back")
        // The field itself: select it, type, and leave it.
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        let field = first.contentView.map(fields)?.first { $0.isEditable }
        check(await wait { field?.stringValue == "800" }, "the field shows the default again")
        first.makeFirstResponder(field)
        (field?.currentEditor() as? NSTextView)?.insertText("650", replacementRange: NSRange(location: 0, length: 3))
        check(await wait { model.maxCharacters == 650 }, "typing in the field works (\(model.maxCharacters))")
        (field?.currentEditor() as? NSTextView)?.insertText("x", replacementRange: NSRange(location: 3, length: 0))
        try? await Task.sleep(nanoseconds: 300_000_000)
        picture("general-typo")
        first.makeFirstResponder(nil)
        check(await wait { field?.stringValue == "650" && model.typedLength == nil } && model.maxCharacters == 650, "leaving it tidies up a typo (\(field?.stringValue ?? "no field"))")

        // Return confirms: out of the field, with "Saved" for a moment. Not with a wrong number.
        @MainActor func press(_ text: String, thenReturn field: NSTextField?) async {
            first.makeFirstResponder(field)
            let editor = field?.currentEditor() as? NSTextView
            editor?.insertText(text, replacementRange: NSRange(location: 0, length: editor?.string.utf16.count ?? 0))
            try? await Task.sleep(nanoseconds: 200_000_000)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: first.windowNumber,
                                 context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36).map(first.sendEvent)
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        check(await wait { !model.lengthSaved }, "Saved goes away")
        await press("600", thenReturn: field)
        check(field?.currentEditor() == nil && model.lengthSaved && model.maxCharacters == 600 && saved().maxCharacters == 600, "Return leaves the field and says Saved")
        picture("general-saved")
        check(await wait { !model.lengthSaved }, "for a moment")
        await press("99999", thenReturn: field)
        check(field?.currentEditor() != nil && !model.lengthSaved && model.maxCharacters == 600, "Return with a wrong number stays in the field")
        picture("general-wrong")
        first.makeFirstResponder(nil)
        check(await wait { field?.stringValue == "600" } && !model.lengthSaved, "leaving it then brings the last number back")

        var login = LoginItem.State.off
        struct Refused: LocalizedError { var errorDescription: String? { "not allowed" } }
        model.loginItem = LoginItem(state: { login }, turnOn: { login = .on }, turnOff: { login = .off })
        model.setOpenAtLogin(true)
        check(model.loginItemState == .on, "Open at login turns on")
        login = .off; model.refreshLoginItem()
        check(model.loginItemState == .off, "follows a change in System Settings")
        model.loginItem.turnOn = { login = .needsApproval; throw Refused() }
        model.setOpenAtLogin(true)
        check(model.loginItemState == .needsApproval && model.loginItemMessage == nil, "asks for approval when macOS wants it")
        model.settingsTab = .general
        try? await Task.sleep(nanoseconds: 400_000_000)
        picture("general-approval")
        model.setOpenAtLogin(false)
        model.loginItem.turnOn = { throw Refused() }
        model.setOpenAtLogin(true)
        check(model.loginItemState == .off && model.loginItemMessage?.contains("not allowed") == true, "and says why it didn't work")
        model.loginItemMessage = nil

        // The text box: what isn't spoken stays, selected, and the counter counts what would be read.
        model.engine = .say
        model.maxCharacters = 400; model.maxTogether = 1
        model.draft = "**" + String(repeating: "a", count: 399) + "**"
        check(model.draftLength == 399, "the counter ignores markdown (\(model.draftLength))")
        model.muted = true
        model.draft = "Keep me"
        model.speakDraft()
        let main = NSApp.windows.first { $0.isVisible && $0.title == "Sonic Boom" }
        func textView(_ view: NSView) -> NSTextView? { (view as? NSTextView) ?? view.subviews.lazy.compactMap(textView).first }
        let box = main?.contentView.flatMap(textView)
        check(await wait { box?.selectedRange() == NSRange(location: 0, length: 7) } && model.draft == "Keep me", "muted: the text stays, selected")
        model.muted = false
        model.controller.runSay = { _, _ in try await Task.sleep(nanoseconds: 60_000_000_000) }
        model.controller.speak("someone else", engine: .say, voice: "", speaker: "other")
        model.speakDraft()
        check(model.draft == "Keep me" && model.statusIsError, "and when no more may speak (\(model.status))")
        model.controller.stop()
        try? await Task.sleep(nanoseconds: 100_000_000)
        model.speakDraft()
        check(model.draft.isEmpty && model.isSpeaking, "spoken text is cleared")
        model.controller.stop()
        model.maxCharacters = 800; model.maxTogether = 10; model.cloudFallback = true

        // About shows the icon in its own violet, whatever icon style this Mac uses.
        let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
        AboutSettings.icon.draw(in: NSRect(x: 0, y: 0, width: 100, height: 100))
        NSGraphicsContext.restoreGraphicsState()
        let tile = small.colorAt(x: 50, y: 13)!   // above the bubble
        check(tile.blueComponent > 0.8 && tile.greenComponent < 0.4, "About shows the violet icon (\(tile))")

        for front in [true, false] {
            if front { NSApp.activate(ignoringOtherApps: true); first.makeKeyAndOrderFront(nil) } else { NSApp.deactivate() }
            try? await Task.sleep(nanoseconds: 500_000_000)
            check(first.titleVisibility == .hidden && first.titlebarAppearsTransparent && first.title == "Settings",
                  "no title bar strip or title, \(front ? "in front" : "behind other windows")")
            picture(front ? "front" : "behind")
        }
        NSApp.activate(ignoringOtherApps: true)

        // Changing pages must not flash a title. macOS shows it again each time, and the app must have
        // hidden it again before anything else runs. The newest watcher is told first, so the app sets
        // up its own again after these, and they see what it left.
        var changes = 0
        var flashes = 0
        func look(_ window: NSWindow) {
            changes += 1
            if window.titleVisibility != .hidden || window.title != "Settings" { flashes += 1 }
        }
        let watchers = [first.observe(\.titleVisibility) { window, _ in MainActor.assumeIsolated { look(window) } },
                        first.observe(\.title) { window, _ in MainActor.assumeIsolated { look(window) } }]
        model.attachSettings(first)
        for tab in SettingsTab.allCases + SettingsTab.allCases.reversed() {
            model.settingsTab = tab
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        watchers.forEach { $0.invalidate() }
        check(changes > 0 && flashes == 0, "no title flashes while changing pages (\(flashes) flashes in \(changes) changes)")

        // Picking a page in the sidebar.
        func table(_ view: NSView) -> NSTableView? { (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first }
        if let list = first.contentView.flatMap(table) {
            first.makeFirstResponder(list)
            list.selectRowIndexes([2], byExtendingSelection: false)
            check(await wait { model.settingsTab == .voices }, "the sidebar changes the page (\(model.settingsTab.title))")
            list.deselectAll(nil)
            try? await Task.sleep(nanoseconds: 300_000_000)
            check(model.settingsTab == .voices, "and some page is always chosen")
        } else { check(false, "the sidebar is a list") }

        // The orange marks.
        model.engine = .doubao
        check((model.settingsWarning(.providers) != nil) == (model.keySource(.doubao) == .none), "API Providers is marked only without a key")
        model.engine = .say
        check(model.settingsWarning(.providers) == nil, "the built-in voice needs no key")
        model.updateCache = Updates.Cache(lastChecked: Date(), latestVersion: "99.0.0")
        check(model.settingsWarning(.about) == "Sonic Boom 99.0.0 is available", "About is marked when there's an update")
        // The other half of About, with both marks showing.
        model.engine = .elevenlabs
        model.settingsTab = .about
        try? await Task.sleep(nanoseconds: 400_000_000)
        /// The biggest scrolling view: the page itself.
        func scrollViews(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews) }
        if let page = first.contentView.map(scrollViews)?.max(by: { $0.frame.width < $1.frame.width }), let document = page.documentView {
            document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.frame.height : 0))
            check(document.frame.height > page.frame.height, "a long page scrolls")
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        picture("about-end")
        check(model.updateStatus.hasPrefix("Sonic Boom 99.0.0 is available."), "and says so (\(model.updateStatus))")
        model.updateCache = Updates.Cache(lastChecked: Date(), latestVersion: model.currentVersion)
        check(model.settingsWarning(.about) == nil && model.updateStatus == "Sonic Boom \(model.currentVersion) is up to date.", "not when up to date")
        model.updateCache = Updates.Cache()
        check(model.updateStatus == "Not checked yet.", "nor before the first check")

        // Closing and opening again.
        first.performClose(nil)
        check(await wait { window == nil }, "it closes")
        model.openSettings(.about)
        check(await wait { window?.frame.size == size && model.settingsTab == .about }, "and opens again on About, the same size")
        commandComma()
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(model.settingsTab == .about, "⌘, keeps the page while Settings is open (\(model.settingsTab.title))")
        window?.performClose(nil)
        _ = await wait { window == nil }
        try? await Task.sleep(nanoseconds: 500_000_000)   // no one is faster than that
        commandComma()
        check(await wait { window?.frame.size == size } && model.settingsTab == .general, "but after closing it opens on General")
        try? await Task.sleep(nanoseconds: 50_000_000)   // nothing to capture in its very first moment
        picture("reopened")
        finish()
    }

    @MainActor static func finish() {
        print("\(passed) passed, \(failed) failed")
        fflush(stdout)
        exit(failed == 0 ? 0 : 1)
    }
}
SWIFT

swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" "$OUT"/src/*.swift -o "$APP/Contents/MacOS/SonicBoom"
codesign --force -s - "$APP" 2>/dev/null   # its ID was changed above; unsigned, it may open no window
status=0
SONIC_BOOM_HOME="$OUT/home" SONIC_BOOM_NO_UPDATE_CHECK=1 "$APP/Contents/MacOS/SonicBoom" | tee "$OUT/log" || status=$?
grep -q ' passed, ' "$OUT/log" || { echo "FAIL the app quit before the checks were done"; exit 1; }
exit "$status"
