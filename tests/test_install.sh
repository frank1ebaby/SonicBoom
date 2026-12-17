#!/usr/bin/env bash
# scripts/install.sh and scripts/uninstall.sh against throwaway folders: a fake home and a stand-in
# for /Applications per case, and a throwaway Keychain item. Needs an existing build (scripts/build.sh).
# Never touches the real /Applications, ~/Applications, ~/.local/bin, ~/.sonic-boom or the real
# Keychain item, and never quits the running app.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -x "$ROOT/build/Sonic Boom.app/Contents/MacOS/SonicBoom" ]] || { echo "Run scripts/build.sh first."; exit 1; }
REAL_HOME="$HOME"   # only for `security`, which finds the login keychain through HOME
NEW_ID="io.github.frank1ebaby.sonic-boom"
OLD_ID="local.sonic-boom.app"

# Everything happens inside one new temp folder. The only delete is this cleanup, and it runs only
# if that folder really was created by mktemp under the system temp folder.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sonic-boom-install-test.XXXXXX")" || { echo "mktemp failed"; exit 1; }
[[ -d "$TMP" && "$TMP" == *"/sonic-boom-install-test."* ]] || { echo "bad temp folder"; exit 1; }
SVC="Sonic Boom test $(basename "$TMP")"   # throwaway Keychain service, never "Sonic Boom"
cleanup() {
    chmod -R u+w "$TMP" 2>/dev/null
    security delete-generic-password -s "$SVC" -a api-keys >/dev/null 2>&1
    rm -rf -- "$TMP"
}
trap cleanup EXIT
pass=0; fail=0

check() {  # name, actual, expected substring
    if [[ "$2" == *"$3"* ]]; then pass=$((pass + 1)); echo "ok   $1"
    else fail=$((fail + 1)); echo "FAIL $1"; echo "     expected: $3"; echo "     got: $2"; fi
}
refute() {  # name, actual, substring that must not appear
    if [[ "$2" != *"$3"* ]]; then pass=$((pass + 1)); echo "ok   $1"
    else fail=$((fail + 1)); echo "FAIL $1"; echo "     must not contain: $3"; echo "     got: $2"; fi
}

# A new, empty home per case, with its own stand-in for /Applications (nothing deleted between cases).
home() { local h; h="$(mktemp -d "$TMP/home.XXXXXX")"; mkdir -p "$h/SystemApps"; echo "$h"; }
guard() { [[ "$1" == "$TMP"/home.* ]] || { echo "refusing: $1 is not a test home"; return 1; }; }
inst() { guard "$1" || return 1
    HOME="$1" PATH="$1/.local/bin:/usr/bin:/bin" SONIC_BOOM_INSTALL_TEST=1 SONIC_BOOM_SYSTEM_APPS="$1/SystemApps" \
        "$ROOT/scripts/install.sh" "${@:2}" 2>&1; echo "exit=$?"; }
uninst() { guard "$1" || return 1
    HOME="$1" PATH="/usr/bin:/bin" SONIC_BOOM_INSTALL_TEST=1 SONIC_BOOM_SYSTEM_APPS="$1/SystemApps" \
        SONIC_BOOM_KEYCHAIN_SERVICE="$SVC" SONIC_BOOM_KEYCHAIN_HOME="$REAL_HOME" "$ROOT/scripts/uninstall.sh" "${@:2}" 2>&1; echo "exit=$?"; }
# A fake app folder with the given bundle ID.
mkapp() { mkdir -p "$1/Contents"; /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $2" "$1/Contents/Info.plist" >/dev/null; }
appid() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>&1; }

echo "== install"
h="$(home)"
out="$(inst "$h")"
check "fresh: succeeds" "$out" "exit=0"
check "fresh: app in the system apps folder" "$(appid "$h/SystemApps/Sonic Boom.app")" "$NEW_ID"
check "fresh: boom linked to it" "$(readlink "$h/.local/bin/boom")" "$h/SystemApps/Sonic Boom.app/Contents/MacOS/SonicBoom"
check "fresh: nothing in ~/Applications" "$(ls "$h/Applications" 2>&1)" "No such file"
check "fresh: no staging folder left" "$(ls -A "$h/SystemApps")" "Sonic Boom.app"
refute "fresh: no staging folder left (2)" "$(ls -A "$h/SystemApps")" ".sonic-boom-install"
out="$(inst "$h")"
check "reinstall: succeeds" "$out" "exit=0"
rm "$h/.local/bin/boom"; ln -s "/Old Place/Sonic Boom.app/Contents/MacOS/SonicBoom" "$h/.local/bin/boom"
out="$(inst "$h")"
check "reinstall over an old Sonic Boom link: succeeds" "$out" "exit=0"
check "reinstall: boom points at the new app" "$(readlink "$h/.local/bin/boom")" "$h/SystemApps/Sonic Boom.app"

h="$(home)"; mkapp "$h/SystemApps/Sonic Boom.app" "$OLD_ID"
out="$(inst "$h")"
check "replaces an app with the old bundle ID" "$out$(appid "$h/SystemApps/Sonic Boom.app")" "$NEW_ID"

h="$(home)"; mkapp "$h/Applications/Sonic Boom.app" "$OLD_ID"
out="$(inst "$h")"
check "older ~/Applications copy: succeeds" "$out" "exit=0"
check "older ~/Applications copy: removed" "$out$(ls "$h/Applications/Sonic Boom.app" 2>&1)" "Removed the older copy"
check "older ~/Applications copy: gone" "$(ls "$h/Applications/Sonic Boom.app" 2>&1)" "No such file"

h="$(home)"; mkapp "$h/Applications/Sonic Boom.app" com.example.other
out="$(inst "$h")"
check "someone else's app in ~/Applications: install succeeds" "$out" "exit=0"
check "someone else's app in ~/Applications: untouched" "$(appid "$h/Applications/Sonic Boom.app")" "com.example.other"

h="$(home)"
out="$(inst "$h" --user)"
check "--user: succeeds" "$out" "exit=0"
check "--user: app in ~/Applications" "$(appid "$h/Applications/Sonic Boom.app")" "$NEW_ID"
check "--user: boom linked to it" "$(readlink "$h/.local/bin/boom")" "$h/Applications/Sonic Boom.app"
check "--user: system apps folder untouched" "$(ls -A "$h/SystemApps" | wc -l | tr -d ' ')" "0"

h="$(home)"; mkapp "$h/SystemApps/Sonic Boom.app" "$NEW_ID"
out="$(inst "$h" --user)"
check "--user with a system copy: succeeds, with a note" "$out" "It was left alone"
check "--user with a system copy: system copy untouched" "$(appid "$h/SystemApps/Sonic Boom.app")" "$NEW_ID"
check "--user with a system copy: boom uses the user copy" "$(readlink "$h/.local/bin/boom")" "$h/Applications/"

h="$(home)"; chmod 555 "$h/SystemApps"
out="$(inst "$h")"
chmod 755 "$h/SystemApps"
check "system folder not writable: stops" "$out" "exit=1"
check "system folder not writable: offers --user" "$out" "scripts/install.sh --user"
check "system folder not writable: nothing changed" "$(ls -A "$h/SystemApps" | wc -l | tr -d ' ')$(ls -A "$h/.local" 2>&1)" "0ls:"

h="$(home)"
out="$(inst "$h" --global)"
check "unknown option: refused" "$out" "Usage: scripts/install.sh [--user]"
check "unknown option: exit 1" "$out" "exit=1"
out="$(HOME="$h" PATH=/usr/bin:/bin SONIC_BOOM_INSTALL_TEST=1 "$ROOT/scripts/install.sh" 2>&1; echo "exit=$?")"
check "test mode without a stand-in /Applications: refused" "$out" "needs SONIC_BOOM_SYSTEM_APPS"
check "test mode without a stand-in: nothing installed" "$(ls -A "$h/SystemApps" | wc -l | tr -d ' ')" "0"

echo "== install conflicts"
h="$(home)"; mkdir -p "$h/.local/bin"; echo "their tool" > "$h/.local/bin/boom"
out="$(inst "$h")"
check "other boom file: stops" "$out" "exit=1"
check "other boom file: says why" "$out" "a different boom is already at ~/.local/bin/boom"
check "other boom file: untouched" "$(cat "$h/.local/bin/boom")" "their tool"
check "other boom file: no app installed" "$(ls -A "$h/SystemApps" | wc -l | tr -d ' ')" "0"

h="$(home)"; mkdir -p "$h/.local/bin"; ln -s /usr/bin/true "$h/.local/bin/boom"
out="$(inst "$h")"
check "other boom link: stops, names the target" "$out" "a link to /usr/bin/true"
check "other boom link: untouched" "$(readlink "$h/.local/bin/boom")" "/usr/bin/true"

h="$(home)"; mkdir -p "$h/.local/bin/boom/keep"
out="$(inst "$h")"
check "boom folder: stops, untouched" "$out$(ls -d "$h/.local/bin/boom/keep")" "exit=1"

h="$(home)"; mkapp "$h/SystemApps/Sonic Boom.app" com.example.other
out="$(inst "$h")"
check "other app with our name: stops" "$out" "a different app is already at"
check "other app with our name: untouched" "$(appid "$h/SystemApps/Sonic Boom.app")" "com.example.other"
check "other app with our name: no boom linked" "$(ls -A "$h/.local/bin" 2>&1)" "No such file"

h="$(home)"; echo "a file" > "$h/SystemApps/Sonic Boom.app"
out="$(inst "$h")"
check "a file with the app's name: stops, untouched" "$out$(cat "$h/SystemApps/Sonic Boom.app")" "a file"

h="$(home)"; mkdir -p "$h/elsewhere"; mkapp "$h/elsewhere/Sonic Boom.app" "$NEW_ID"
ln -s "$h/elsewhere/Sonic Boom.app" "$h/SystemApps/Sonic Boom.app"
out="$(inst "$h")"
check "a link with the app's name: stops" "$out" "exit=1"
check "a link with the app's name: untouched" "$(readlink "$h/SystemApps/Sonic Boom.app")" "$h/elsewhere"

echo "== uninstall"
h="$(home)"; inst "$h" >/dev/null; mkapp "$h/Applications/Sonic Boom.app" "$OLD_ID"
mkdir -p "$h/.sonic-boom"; echo '{}' > "$h/.sonic-boom/settings.json"
out="$(uninst "$h")"
check "default: succeeds" "$out" "exit=0"
check "default: system app removed" "$(ls "$h/SystemApps/Sonic Boom.app" 2>&1)" "No such file"
check "default: ~/Applications copy removed" "$(ls "$h/Applications/Sonic Boom.app" 2>&1)" "No such file"
check "default: boom removed" "$(ls "$h/.local/bin/boom" 2>&1)" "No such file"
check "default: settings kept" "$(cat "$h/.sonic-boom/settings.json")" "{}"
check "default: says what was kept" "$out" "Kept: ~/.sonic-boom"
out="$(uninst "$h")"
check "twice: succeeds" "$out" "exit=0"
refute "twice: removes nothing" "$out" "Removed:"

h="$(home)"; mkapp "$h/SystemApps/Sonic Boom.app" com.example.other
mkdir -p "$h/.local/bin"; echo "their tool" > "$h/.local/bin/boom"
out="$(uninst "$h")"
check "someone else's app: left alone" "$out$(appid "$h/SystemApps/Sonic Boom.app")" "com.example.other"
check "someone else's app: says so" "$out" "is not Sonic Boom"
check "someone else's boom: left alone" "$(cat "$h/.local/bin/boom")" "their tool"

h="$(home)"; inst "$h" >/dev/null; chmod 555 "$h/SystemApps"
out="$(uninst "$h")"
chmod 755 "$h/SystemApps"
check "system folder not writable: reports it" "$out" "Not removed:"
check "system folder not writable: app still there" "$(appid "$h/SystemApps/Sonic Boom.app")" "$NEW_ID"

h="$(home)"; inst "$h" >/dev/null
mkdir -p "$h/.sonic-boom/logs"; echo "x" > "$h/.sonic-boom/logs/speech.log"
for id in "$NEW_ID" "$OLD_ID"; do
    mkdir -p "$h/Library/Caches/$id" "$h/Library/HTTPStorages/$id" "$h/Library/Preferences" "$h/Library/Saved Application State/$id.savedState"
    echo x > "$h/Library/Preferences/$id.plist"
done
mkdir -p "$h/Library/Caches/com.example.keep"
security add-generic-password -s "$SVC" -a api-keys -w not-a-real-key >/dev/null 2>&1
out="$(uninst "$h" --all)"
check "--all: succeeds" "$out" "exit=0"
check "--all: ~/.sonic-boom removed" "$(ls "$h/.sonic-boom" 2>&1)" "No such file"
check "--all: Keychain item removed" "$out" "Removed: saved API keys"
check "--all: Keychain item gone" "$(security find-generic-password -s "$SVC" -a api-keys 2>&1)" "could not be found"
check "--all: Library leftovers removed" "$(ls "$h/Library/Caches" "$h/Library/HTTPStorages" "$h/Library/Preferences" "$h/Library/Saved Application State" | tr '\n' ' ')" "com.example.keep"
refute "--all: no Sonic Boom IDs left in Library" "$(find "$h/Library" -name '*sonic-boom*')" "sonic-boom"
check "--all: the real Keychain item name was never used" "$out" "Keychain item \"$SVC\""

h="$(home)"; mkdir -p "$h/real-data"; echo "precious" > "$h/real-data/file"; ln -s "$h/real-data" "$h/.sonic-boom"
out="$(uninst "$h" --all)"
check "--all with ~/.sonic-boom as a link: left alone" "$out" "is a link"
check "--all with ~/.sonic-boom as a link: target intact" "$(cat "$h/real-data/file")" "precious"

out="$(HOME="$h" PATH=/usr/bin:/bin SONIC_BOOM_INSTALL_TEST=1 SONIC_BOOM_SYSTEM_APPS="$h/SystemApps" "$ROOT/scripts/uninstall.sh" --all 2>&1; echo "exit=$?")"
check "test mode without a stand-in Keychain item: refused" "$out" "needs SONIC_BOOM_KEYCHAIN_SERVICE"

echo "$pass passed, $fail failed"
((fail == 0))
