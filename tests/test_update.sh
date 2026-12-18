#!/usr/bin/env bash
# boom --update end to end, against stand-ins: a local bare git repo holding a fake v9.9.9 release
# (this checkout with its version bumped), file:// JSON files for GitHub's releases API, a throwaway
# home and a stand-in /Applications. The successful case really clones and builds 9.9.9 (about a
# minute). Needs an existing build (scripts/build.sh). Never touches the real /Applications,
# ~/.local/bin, ~/.sonic-boom or GitHub, and never quits the running app.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILT="$ROOT/build/Sonic Boom.app"
[[ -x "$BUILT/Contents/MacOS/SonicBoom" ]] || { echo "Run scripts/build.sh first."; exit 1; }
CURRENT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILT/Contents/Info.plist")"

# Everything happens inside one new temp folder. The only delete is this cleanup, and it runs only
# if that folder really was created by mktemp under the system temp folder.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sonic-boom-update-test.XXXXXX")" || { echo "mktemp failed"; exit 1; }
[[ -d "$TMP" && "$TMP" == *"/sonic-boom-update-test."* ]] || { echo "bad temp folder"; exit 1; }
trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -rf -- "$TMP"' EXIT
pass=0; fail=0
check() {  # name, actual, expected substring
    if [[ "$2" == *"$3"* ]]; then pass=$((pass + 1)); echo "ok   $1"
    else fail=$((fail + 1)); echo "FAIL $1"; echo "     expected: $3"; echo "     got: $2"; fi
}
check_not() {  # name, actual, substring that must NOT appear
    if [[ "$2" != *"$3"* ]]; then pass=$((pass + 1)); echo "ok   $1"
    else fail=$((fail + 1)); echo "FAIL $1"; echo "     must not contain: $3"; echo "     got: $2"; fi
}
appver() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>&1; }

echo "== setup (a fake v9.9.9 release in a local repo)"
WORK="$TMP/work"; mkdir -p "$WORK" "$TMP/tmp"
# This checkout as it is now (tracked and new files, nothing git-ignored), so the release under test
# carries the code being tested.
(cd "$ROOT" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf -) | (cd "$WORK" && tar -xf -)
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 9.9.9' "$WORK/app/Info.plist"
g() { git -C "$WORK" -c user.name=test -c user.email=test@example.invalid -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
# v9.9.9 is annotated, like a real release tag; v9.9.8 is a plain tag whose Info.plist says 9.9.9.
g init -q && g add -A && g commit -q -m "fake 9.9.9" && g tag -a v9.9.9 -m "Sonic Boom 9.9.9" && g tag v9.9.8
git clone -q --bare "$WORK" "$TMP/remote.git" || { echo "couldn't make the bare repo"; exit 1; }
for name in current:"v$CURRENT" new:v9.9.9 missing:v8.8.8 mismatch:v9.9.8; do
    printf '{"tag_name":"%s","name":"test"}' "${name#*:}" > "$TMP/${name%%:*}.json"
done
echo "not json" > "$TMP/broken.json"

# A throwaway install of the current build.
h="$(mktemp -d "$TMP/home.XXXXXX")"; mkdir -p "$h/SystemApps" "$h/.sonic-boom"
echo '{"engine":"say"}' > "$h/.sonic-boom/settings.json"
HOME="$h" PATH=/usr/bin:/bin SONIC_BOOM_INSTALL_TEST=1 SONIC_BOOM_SYSTEM_APPS="$h/SystemApps" "$ROOT/scripts/install.sh" >/dev/null 2>&1
check "setup: current build installed" "$(appver "$h/SystemApps/Sonic Boom.app")" "$CURRENT"

# boom --update from the throwaway install, against one of the JSON stand-ins.
update() {
    HOME="$h" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$TMP/tmp" \
        SONIC_BOOM_UPDATE_TEST=1 SONIC_BOOM_RELEASES_URL="file://$TMP/$1.json" SONIC_BOOM_REPO_URL="file://$TMP/remote.git" \
        SONIC_BOOM_INSTALL_TEST=1 SONIC_BOOM_SYSTEM_APPS="$h/SystemApps" \
        "$h/.local/bin/boom" --update 2>&1
    echo "exit=$?"
}

echo "== refusals and failures (nothing changes)"
out="$(HOME="$h" SONIC_BOOM_UPDATE_TEST=1 SONIC_BOOM_RELEASES_URL="file://$TMP/new.json" "$BUILT/Contents/MacOS/SonicBoom" --cli --update 2>&1; echo "exit=$?")"
check "a build folder copy: refused" "$out" "updates an installed Sonic Boom"
check "a build folder copy: exit 1" "$out" "exit=1"
out="$(update current)"
check "same version: up to date" "$out" "Sonic Boom $CURRENT is up to date."
check "same version: exit 0" "$out" "exit=0"
out="$(update broken)"
check "unreadable answer: says so" "$out" "couldn't check for updates"
check "unreadable answer: exit 1" "$out" "exit=1"
out="$(update missing)"
check "tag not in the repo: says so" "$out" "couldn't download v8.8.8"
check "tag not in the repo: exit 1" "$out" "exit=1"
out="$(update mismatch)"
check "tag and Info.plist disagree: refused" "$out" "says it is version 9.9.9"
check "after the failures: app unchanged" "$(appver "$h/SystemApps/Sonic Boom.app")" "$CURRENT"
check "after the failures: no temp clone left" "$(ls -A "$TMP/tmp" | wc -l | tr -d ' ')" "0"

echo "== the update (clones and builds v9.9.9; about a minute)"
out="$(update new)"
check "update: succeeds" "$out" "exit=0"
check "update: says what it does" "$out" "Updating Sonic Boom $CURRENT → 9.9.9"
check "update: done" "$out" "Updated to 9.9.9."
check_not "update: no git tag warning" "$out" "is not a commit"
check "update: the new app is installed" "$(appver "$h/SystemApps/Sonic Boom.app")" "9.9.9"
check "update: boom --version" "$(HOME="$h" "$h/.local/bin/boom" --version 2>&1)" "Sonic Boom 9.9.9"
check "update: boom still points at the app" "$(readlink "$h/.local/bin/boom")" "$h/SystemApps/Sonic Boom.app"
check "update: settings untouched" "$(cat "$h/.sonic-boom/settings.json")" '{"engine":"say"}'
check "update: no temp clone left" "$(ls -A "$TMP/tmp" | wc -l | tr -d ' ')" "0"
check "update: no staging folder left" "$(ls -A "$h/SystemApps")" "Sonic Boom.app"
out="$(update new)"
check "again: up to date" "$out" "Sonic Boom 9.9.9 is up to date."

echo "$pass passed, $fail failed"
((fail == 0))
