#!/usr/bin/env bash
# scripts/get.sh (the curl installer) end to end, against stand-ins: local bare git repos holding
# fake releases made from this checkout, a throwaway home and a stand-in /Applications. The script is
# fed to bash on stdin, exactly as `curl … | bash` does. The two successful cases really clone and
# build (a minute or two). Never touches the real /Applications, ~/.local/bin, ~/.sonic-boom or
# GitHub, and never quits the running app.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Everything happens inside one new temp folder. The only delete is this cleanup, and it runs only
# if that folder really was created by mktemp under the system temp folder.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sonic-boom-get-test.XXXXXX")" || { echo "mktemp failed"; exit 1; }
[[ -d "$TMP" && "$TMP" == *"/sonic-boom-get-test."* ]] || { echo "bad temp folder"; exit 1; }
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

echo "== setup (fake releases in local repos)"
WORK="$TMP/work"; mkdir -p "$WORK" "$TMP/tmp"
# This checkout as it is now (tracked and new files, nothing git-ignored).
(cd "$ROOT" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf -) | (cd "$WORK" && tar -xf -)
g() { git -C "$WORK" -c user.name=test -c user.email=test@example.invalid -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
setver() { /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $1" "$WORK/app/Info.plist"; }
# good.git: v9.9.9 (a plain tag), then v9.10.0 (numerically higher, annotated like a real release)
# and a v10.0.0-beta that must be ignored.
setver 9.9.9;  g init -q && g add -A && g commit -q -m "9.9.9" && g tag v9.9.9
setver 9.10.0; g commit -q -am "9.10.0" && g tag -a v9.10.0 -m "Sonic Boom 9.10.0" && g tag v10.0.0-beta
git clone -q --bare "$WORK" "$TMP/good.git" || { echo "couldn't make good.git"; exit 1; }
# mismatch.git: the highest tag, v11.0.0, holds an Info.plist that says 9.10.0.
g tag -a v11.0.0 -m "Sonic Boom 11.0.0" && git clone -q --bare "$WORK" "$TMP/mismatch.git" || { echo "couldn't make mismatch.git"; exit 1; }
# empty.git: a repository with no release tags.
git init -q --bare "$TMP/empty.git"

home() { local h; h="$(mktemp -d "$TMP/home.XXXXXX")"; mkdir -p "$h/SystemApps"; echo "$h"; }
get() {  # get HOME REPO [args…] — pipe get.sh into bash, like curl | bash
    local h="$1" repo="$2"; shift 2
    HOME="$h" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$TMP/tmp" \
        SONIC_BOOM_UPDATE_TEST=1 SONIC_BOOM_REPO_URL="$repo" \
        SONIC_BOOM_INSTALL_TEST=1 SONIC_BOOM_SYSTEM_APPS="$h/SystemApps" \
        bash -s -- "$@" < "$ROOT/scripts/get.sh" 2>&1
    echo "exit=$?"
}

echo "== refusals and failures (nothing installed)"
h="$(home)"
out="$(get "$h" "file://$TMP/good.git" --bogus)"
check "unknown option: usage" "$out" "Usage: get.sh [--user]"
check "unknown option: exit 2" "$out" "exit=2"
out="$(get "$h" "file://$TMP/missing.git")"
check "unreachable repo: says so" "$out" "Couldn't reach"
check "unreachable repo: exit 1" "$out" "exit=1"
out="$(get "$h" "file://$TMP/empty.git")"
check "no release tags: says so" "$out" "No Sonic Boom release found"
out="$(get "$h" "file://$TMP/mismatch.git")"
check "tag and Info.plist disagree: refused" "$out" "Release v11.0.0 says it is version 9.10.0. Nothing was installed."
check "tag and Info.plist disagree: exit 1" "$out" "exit=1"
check "after the failures: nothing installed" "$(ls -A "$h/SystemApps" | wc -l | tr -d ' ')" "0"
check "after the failures: no boom link" "$( [[ -e "$h/.local/bin/boom" || -L "$h/.local/bin/boom" ]] && echo yes || echo no)" "no"
check "after the failures: no temp folder left" "$(ls -A "$TMP/tmp" | wc -l | tr -d ' ')" "0"

echo "== install (clones and builds v9.10.0)"
h="$(home)"; mkdir -p "$h/.sonic-boom"; echo '{"engine":"say"}' > "$h/.sonic-boom/settings.json"
out="$(get "$h" "file://$TMP/good.git")"
check "install: succeeds" "$out" "exit=0"
check "install: picks the highest plain tag" "$out" "Downloading Sonic Boom 9.10.0"
check "install: done" "$out" "Sonic Boom 9.10.0 is installed."
check_not "install: no git tag warning" "$out" "is not a commit"
check "install: app in /Applications stand-in" "$(appver "$h/SystemApps/Sonic Boom.app")" "9.10.0"
check "install: boom --version" "$(HOME="$h" "$h/.local/bin/boom" --version 2>&1)" "Sonic Boom 9.10.0"
check "install: boom links to the app" "$(readlink "$h/.local/bin/boom")" "$h/SystemApps/Sonic Boom.app"
check "install: PATH hint says how" "$out" "export PATH=\"\$HOME/.local/bin:\$PATH\""
check "install: settings kept" "$(cat "$h/.sonic-boom/settings.json")" '"engine":"say"'
check "install: no temp folder left" "$(ls -A "$TMP/tmp" | wc -l | tr -d ' ')" "0"

echo "== install --user (clones and builds again)"
h="$(home)"
out="$(get "$h" "file://$TMP/good.git" --user)"
check "--user: succeeds" "$out" "exit=0"
check "--user: app in ~/Applications" "$(appver "$h/Applications/Sonic Boom.app")" "9.10.0"
check "--user: /Applications untouched" "$(ls -A "$h/SystemApps" | wc -l | tr -d ' ')" "0"
check "--user: no temp folder left" "$(ls -A "$TMP/tmp" | wc -l | tr -d ' ')" "0"

echo "$pass passed, $fail failed"
((fail == 0))
