#!/usr/bin/env bash
# Tests for app/ShellEnvironment.swift: reading ~/.zshrc settings through a pipe, never a file.
# Each case runs under `env -i`, so values can only come from the zshrc being tested.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/main.swift" <<'EOF'
import Foundation
// usage: probe <timeout> [NAME | ?NAME ...]   (?NAME reports presence only, never the value)
// Keeps the names asked about, or only those in PROBE_KEEP (comma-separated) when it is set.
// or: probe newpath   (whether a new Terminal window's PATH has ~/.local/bin)
let args = CommandLine.arguments
if args.count > 1, args[1] == "newpath" {
    let path = ShellEnvironment.newWindowPath()
    let wanted = (ProcessInfo.processInfo.environment["HOME"] ?? "") + "/.local/bin"
    print(path == nil ? "unknown" : path!.split(separator: ":").contains(Substring(wanted)) ? "found" : "missing")
    exit(0)
}
let started = Date()
let asked = Set(args.dropFirst(2).map { $0.hasPrefix("?") ? String($0.dropFirst()) : $0 })
let keep = ProcessInfo.processInfo.environment["PROBE_KEEP"].map { Set($0.split(separator: ",").map(String.init)) } ?? asked
let env = ShellEnvironment.capture(keeping: keep, timeout: Double(args[1]) ?? 10)
print(String(format: "elapsed=%.1f", Date().timeIntervalSince(started)))
guard let env else { print("result=nil"); exit(0) }
print("result=ok")
for name in args.dropFirst(2) {
    if name.hasPrefix("?") {
        let key = String(name.dropFirst())
        print("\(key)=\(env[key] == nil ? "<missing>" : "<present>")")
    } else {
        print("\(name)=\(env[name].map { $0.replacingOccurrences(of: "\n", with: "\\n") } ?? "<missing>")")
    }
}
EOF
swiftc -O -o "$TMP/probe" "$ROOT/app/ShellEnvironment.swift" "$TMP/main.swift" 2>&1 | grep -E 'error' && exit 1

pass=0 fail=0
check() {  # check NAME OUTPUT EXPECTED_SUBSTRING
    if [[ "$2" == *"$3"* ]]; then pass=$((pass + 1)); echo "ok   $1"
    else fail=$((fail + 1)); echo "FAIL $1 (wanted: $3)"; printf '     %s\n' "$2"; fi
}
zshrc() {  # zshrc DIR CONTENT — make a ZDOTDIR with this .zshrc
    mkdir -p "$1"; printf '%s\n' "$2" > "$1/.zshrc"
}
probe() {  # probe ZDOTDIR TIMEOUT NAMES...
    local dir="$1"; shift
    env -i HOME="$TMP" ZDOTDIR="$dir" PATH=/usr/bin:/bin TMPDIR="$TMP/tmp" "$TMP/probe" "$@"
}
mkdir -p "$TMP/tmp"

zshrc "$TMP/plain" 'export BOOM_TEST_KEY=s3cret-value'
check "reads an export from .zshrc" "$(probe "$TMP/plain" 10 BOOM_TEST_KEY)" "BOOM_TEST_KEY=s3cret-value"

zshrc "$TMP/noisy" $'echo "Welcome banner"; printf "stray\\0bytes"\nexport BOOM_TEST_KEY=after-noise'
check "ignores .zshrc output" "$(probe "$TMP/noisy" 10 BOOM_TEST_KEY)" "BOOM_TEST_KEY=after-noise"

zshrc "$TMP/tricky" $'export BOOM_TEST_MULTI=$\'a=b\\nline two\''
check "keeps '=' and newlines in values" "$(probe "$TMP/tricky" 10 BOOM_TEST_MULTI)" 'BOOM_TEST_MULTI=a=b\nline two'

zshrc "$TMP/holder" $'sleep 30 &!\nexport BOOM_TEST_KEY=held'
out="$(probe "$TMP/holder" 10 BOOM_TEST_KEY)"
check "background job holding the pipe: value" "$out" "BOOM_TEST_KEY=held"
check "background job holding the pipe: no wait" "$out" "elapsed=0."

zshrc "$TMP/mixed" $'export OTHER_SECRET=not-ours\nexport BOOM_TEST_KEY=ours'
out="$(env -i HOME="$TMP" ZDOTDIR="$TMP/mixed" PATH=/usr/bin:/bin TMPDIR="$TMP/tmp" PROBE_KEEP=BOOM_TEST_KEY "$TMP/probe" 10 '?OTHER_SECRET' '?BOOM_TEST_KEY')"
check "keeps only the names asked for: ours" "$out" "BOOM_TEST_KEY=<present>"
check "keeps only the names asked for: others dropped" "$out" "OTHER_SECRET=<missing>"

zshrc "$TMP/hang" 'sleep 30'
out="$(probe "$TMP/hang" 2)"
check "hanging .zshrc: gives up" "$out" "result=nil"
check "hanging .zshrc: after the timeout" "$out" "elapsed=2."

# Would a new Terminal window find ~/.local/bin (0.10.1, R3-01)? The app's own PATH, which it gets
# from whatever opened it, doesn't count.
newpath() {  # newpath NAME FILE CONTENT APP_PATH EXPECTED
    local home="$TMP/home-$1"; mkdir -p "$home"; [[ -z "$2" ]] || printf '%s\n' "$3" > "$home/$2"
    check "new window, $1" "$(env -i HOME="$home" PATH="${4//HOME/$home}" TMPDIR="$TMP/tmp" "$TMP/probe" newpath)" "$5"
}
add='export PATH="$HOME/.local/bin:$PATH"'
newpath "nothing set up" "" "" /usr/bin:/bin missing
newpath "nothing set up, app opened from a terminal that has it" "" "" HOME/.local/bin:/usr/bin:/bin missing
newpath "plain PATH in .zshenv, app opened from a terminal that has it" .zshenv 'export PATH=/usr/bin:/bin' HOME/.local/bin:/usr/bin:/bin missing
newpath "set in .zshrc" .zshrc "$add" /usr/bin:/bin found
newpath "set in .zprofile" .zprofile "$add" /usr/bin:/bin found

check "no files written to the temp folder" "$(ls -A "$TMP/tmp" | wc -l | tr -d ' ')" "0"

# The real ~/.zshrc: cloud keys load with no inherited environment (as for a Dock-launched app).
if grep -q 'DOUBAO_API_KEY' "$HOME/.zshrc" 2>/dev/null; then
    out="$(env -i HOME="$HOME" PATH=/usr/bin:/bin "$TMP/probe" 10 '?DOUBAO_API_KEY')"
    check "real ~/.zshrc: Doubao API key loads" "$out" "DOUBAO_API_KEY=<present>"
fi

echo "$pass passed, $fail failed"
((fail == 0))
