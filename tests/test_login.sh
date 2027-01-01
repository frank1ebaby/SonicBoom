#!/usr/bin/env bash
# Starts the real app the way macOS does at login (0.12.1), in a throwaway home: it must stay in the
# menu bar without its window, answer `boom`, and still open the window when asked. Nothing is added to
# this Mac's login items. Shows the app for a few seconds; needs a logged-in desktop.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d /tmp/boom-log.XXXXXX)"   # short: a socket path has a length limit
APP="$OUT/Login Test.app"
cleanup() {
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$APP" 2>/dev/null || true
    rm -rf "$OUT"
}
trap cleanup EXIT

mkdir -p "$APP/Contents/MacOS" "$OUT/src"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier test.sonic-boom.login' "$APP/Contents/Info.plist"
cp "$ROOT"/app/*.swift "$ROOT"/app/Speech/*.swift "$OUT/src/"
sed -i '' 's/^@main$//' "$OUT/src/SonicBoom.swift"   # the test below is the entry instead

cat > "$OUT/src/LoginTest.swift" <<'SWIFT'
import AppKit

@main
enum LoginTest {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--cli" { exit(BoomCLI.run(Array(CommandLine.arguments.dropFirst()))) }
        // Looks at the window every 10 ms for 2.5 s, then asks for it.
        var ticks = 0, seen = 0
        func windows() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0 && $0.title == "Sonic Boom" } }
        Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { _ in
            ticks += 1
            if !windows().isEmpty { seen += 1 }
            if ticks == 250 {
                let result = "seen=\(seen > 0 ? "yes" : "no") before=\(windows().count)"
                MainActor.assumeIsolated { BoomModel.shared.showWindow(activate: false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    try? "\(result) asked=\(windows().count)".write(toFile: ProcessInfo.processInfo.environment["RESULT"]!, atomically: true, encoding: .utf8)
                    exit(0)
                }
            }
        }
        SonicBoomApp.main()
    }
}
SWIFT

cat > "$OUT/open.swift" <<'SWIFT'
// open <app> <home> <result> <login|normal>: opens the app, for "login" with the event macOS sends then.
import AppKit
let a = CommandLine.arguments
let setup = NSWorkspace.OpenConfiguration()
setup.environment = ["SONIC_BOOM_HOME": a[2], "SONIC_BOOM_NO_UPDATE_CHECK": "1", "RESULT": a[3]]
setup.createsNewApplicationInstance = true
setup.activates = false
if a[4] == "login" {
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
                                       returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    event.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)), forKeyword: AEKeyword(keyAEPropData))
    setup.appleEvent = event
}
var done = false
NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: a[1]), configuration: setup) { _, error in
    if let error { print("FAIL couldn't open the app: \(error)") }
    done = true
}
while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
SWIFT

build() {
    swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" "$OUT"/src/*.swift -o "$APP/Contents/MacOS/SonicBoom"
    codesign --force -s - "$APP" 2>/dev/null
}
swiftc "$OUT/open.swift" -o "$OUT/open" & build; wait

passed=0; failed=0
check() { if [[ "$1" == "$2" ]]; then passed=$((passed + 1)); echo "ok   $3"; else failed=$((failed + 1)); echo "FAIL $3 (got: $1)"; fi; }
# start <name> <login|normal> [settings.json]: what the app saw goes in $result, boom's answer in $status.
start() {
    local home="$OUT/$1"; mkdir -p "$home"; [[ -z "${3:-}" ]] || echo "$3" > "$home/settings.json"
    "$OUT/open" "$APP" "$home" "$home/result" "$2"
    status=""; result="nothing"
    for _ in $(seq 100); do
        [[ -n "$status" ]] || status="$(SONIC_BOOM_HOME="$home" "$APP/Contents/MacOS/SonicBoom" --cli --status --json 2>/dev/null | grep -o '"running":true' || true)"
        [[ -s "$home/result" ]] && { result="$(cat "$home/result")"; break; }
        sleep 0.1
    done
}

start a normal;                     check "$result" "seen=yes before=1 asked=1" "opened by hand, the window shows"
start b login;                      check "$result" "seen=no before=0 asked=1" "at login it stays hidden, and opens when asked"
                                    check "$status" '"running":true' "boom gets its answer meanwhile"
start c login '{"compact":true}';   check "$result" "seen=yes before=1 asked=1" "Compact and Pin does show its window"
# A macOS that opens the window at login anyway: an ordinary start, taken for one at login.
sed -i '' 's/let atLogin = LoginItem.startedApp(.*/let atLogin = true/' "$OUT/src/SonicBoom.swift"
grep -q 'let atLogin = true' "$OUT/src/SonicBoom.swift" || { echo "FAIL the test no longer fits the app"; exit 1; }
build
start d normal;                     check "$result" "seen=no before=0 asked=1" "also if macOS opens the window by itself"

echo "$passed passed, $failed failed"
[[ "$failed" == 0 ]]
