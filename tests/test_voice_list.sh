#!/usr/bin/env bash
# Picks voices from the window's Voice list with the arrow keys (app/VoiceComboBox.swift).
# Up to 0.10.0 the keys never got past the second voice (R3-05). Shows a small window for a few
# seconds, without taking the keyboard; needs a logged-in desktop.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

cat > "$OUT/main.swift" <<'SWIFT'
import AppKit
import SwiftUI

final class Model: ObservableObject { @Published var voice = "Bella" }
struct Row: View {
    @ObservedObject var model: Model
    var body: some View {
        VoiceComboBox(text: $model.voice, choices: ["Bella", "Callum", "Sarah", "Tide"], owner: "elevenlabs")
            .frame(width: 260, height: 26).padding(30)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let model = Model()
let window = NSWindow(contentRect: NSRect(x: 200, y: 400, width: 320, height: 90), styleMask: [.titled],
                      backing: .buffered, defer: false)
window.contentView = NSHostingView(rootView: Row(model: model))
window.orderFront(nil)
app.finishLaunching()

func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
func comboBox(in view: NSView) -> NSComboBox? {
    (view as? NSComboBox) ?? view.subviews.lazy.compactMap { comboBox(in: $0) }.first
}
pump(0.4)
guard let content = window.contentView, let box = comboBox(in: content), let cell = box.cell else {
    print("FAIL no Voice field"); exit(1)
}
func press(_ code: UInt16, _ character: Int, _ flags: NSEvent.ModifierFlags = []) {
    let text = String(UnicodeScalar(UInt32(character))!)
    for type in [NSEvent.EventType.keyDown, .keyUp] {
        window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, characters: text,
                                          charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
    }
    pump(0.15)
}
func down() { press(125, NSDownArrowFunctionKey, [.function, .numericPad]) }
func up() { press(126, NSUpArrowFunctionKey, [.function, .numericPad]) }
func enter() {
    press(36, 13)
    waitUntilClosed()
}
/// macOS shows the chosen row for a moment before the list closes.
func waitUntilClosed() {
    for _ in 0..<20 where cell.isAccessibilityExpanded() { pump(0.1) }
    pump(0.1)
}
func start(_ voice: String) {
    cell.setAccessibilityExpanded(false)
    window.makeFirstResponder(nil)
    model.voice = voice
    pump(0.2)
    window.makeFirstResponder(box)
    pump(0.1)
}
var passed = 0, failed = 0
func check(_ wanted: String, _ what: String) {
    if model.voice == wanted, box.stringValue == wanted, !cell.isAccessibilityExpanded() { passed += 1; print("ok   \(what)") }
    else { failed += 1; print("FAIL \(what): voice \(model.voice), shown \(box.stringValue), list open \(cell.isAccessibilityExpanded())") }
}

for (presses, wanted) in [(1, "Callum"), (2, "Sarah"), (3, "Tide")] {
    start("Bella")
    down()   // opens the list
    for _ in 0..<presses { down() }
    enter()
    check(wanted, "Down ×\(presses), Return picks \(wanted)")
}
start("Tide")
down()
up(); up()
enter()
check("Callum", "Up ×2 from the last voice picks Callum")
// Picking the same voice again after typing something else still fills the field.
start("Bella")
down(); down(); enter()
box.currentEditor()?.selectAll(nil)
box.currentEditor()?.insertText("some-other-id")
pump(0.1)
if model.voice != "some-other-id" { failed += 1; print("FAIL typing an ID: \(model.voice)") }
down(); down(); down(); enter()
if model.voice == "Callum" || model.voice == "Bella" { passed += 1; print("ok   a voice can be picked after typing an ID (\(model.voice))") }
else { failed += 1; print("FAIL picking after typing: \(model.voice)") }
print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
SWIFT
swiftc -target "$(uname -m)-apple-macos13.0" "$ROOT/app/VoiceComboBox.swift" "$OUT/main.swift" -o "$OUT/voice-list"
"$OUT/voice-list"
