#!/usr/bin/env bash
# Release copies (0.7.0) end to end, against stand-ins: throwaway self-signed signing identities in a
# throwaway keychain (never the login keychain, never on the keychain search list), scripts/package.sh
# run in a copy of this checkout, file:// JSON files for GitHub's releases API, a stand-in
# Applications folder and a throwaway home. Builds the app twice (about two minutes). Never touches
# the real /Applications, ~/.local/bin, ~/.sonic-boom or GitHub, and never quits the running app.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CURRENT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/app/Info.plist")"
[[ "$(uname -m)" == arm64 ]] || { echo "Releases are arm64-only; run this on Apple Silicon."; exit 1; }

# Everything happens inside one new temp folder. The only deletes are this cleanup (only if that
# folder really was made by mktemp) and the throwaway keychain, by its exact path.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sonic-boom-release-test.XXXXXX")" || { echo "mktemp failed"; exit 1; }
[[ -d "$TMP" && "$TMP" == *"/sonic-boom-release-test."* ]] || { echo "bad temp folder"; exit 1; }
KC="$TMP/signing.keychain-db"
cleanup() {
    [[ -f "$KC" ]] && security delete-keychain "$KC" 2>/dev/null
    chmod -R u+w "$TMP" 2>/dev/null; rm -rf -- "$TMP"
}
trap cleanup EXIT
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
leaf() { codesign -d -r- "$1" 2>&1 | grep -o 'certificate leaf = H"[0-9a-f]*"'; }

echo "== setup: two throwaway signing identities"
SEARCH_BEFORE="$(security list-keychains -d user)"
KCPW="$(uuidgen)"
security create-keychain -p "$KCPW" "$KC" || { echo "couldn't create the test keychain"; exit 1; }
security set-keychain-settings "$KC"
security unlock-keychain -p "$KCPW" "$KC"
check "the test keychain isn't on the search list" "$([[ "$SEARCH_BEFORE" == "$(security list-keychains -d user)" ]] && echo same)" "same"
make_identity() {  # NAME
    local d="$TMP/id-$RANDOM"; mkdir -p "$d"
    printf '[req]\ndistinguished_name = dn\nprompt = no\n[dn]\nCN = %s\n[v3]\nkeyUsage = critical, digitalSignature\nextendedKeyUsage = critical, codeSigning\nbasicConstraints = critical, CA:false\n' "$1" > "$d/cnf"
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$d/key" -out "$d/cert" -days 2 \
        -config "$d/cnf" -extensions v3 >/dev/null 2>&1
    /usr/bin/openssl pkcs12 -export -inkey "$d/key" -in "$d/cert" -out "$d/id.p12" -passout pass:test >/dev/null 2>&1
    security import "$d/id.p12" -k "$KC" -P test -T /usr/bin/codesign >/dev/null
}
make_identity "Sonic Boom Test A"
make_identity "Sonic Boom Test B"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPW" "$KC" >/dev/null 2>&1
ids="$(security find-identity -p codesigning "$KC")"
check "identity A" "$ids" '"Sonic Boom Test A"'
check "identity B" "$ids" '"Sonic Boom Test B"'
sign() { codesign --force --timestamp=none --keychain "$KC" --sign "$1" "$2" >/dev/null 2>&1; }

echo "== package.sh (in a copy of this checkout)"
SRC="$TMP/src"; mkdir -p "$SRC"
(cd "$ROOT" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf -) | (cd "$SRC" && tar -xf -)
g() { git -C "$SRC" -c user.name=test -c user.email=test@example.invalid -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
g init -q && g add -A && g commit -q -m "release $CURRENT"
package() { "$SRC/scripts/package.sh" --identity "${1:-Sonic Boom Test A}" --keychain "$KC" 2>&1; echo "exit=$?"; }

out="$(package)"
check "untagged HEAD: refused" "$out" "HEAD isn't tagged v$CURRENT"
check "untagged HEAD: exit 1" "$out" "exit=1"
g tag -a "v$CURRENT" -m "Sonic Boom $CURRENT"
touch "$SRC/stray.txt"
out="$(package)"
check "dirty tree: refused" "$out" "uncommitted changes"
rm -f -- "$SRC/stray.txt"
out="$(package "No Such Identity")"
check "unknown identity: refused" "$out" 'no code-signing identity named "No Such Identity"'
check "refusals build nothing" "$(ls "$SRC/dist" 2>&1)" "No such file"
out="$(package "Sonic Boom Test A")"
check "package $CURRENT: done" "$out" "Packaged: dist/Sonic-Boom-$CURRENT.zip"
check "package $CURRENT: exit 0" "$out" "exit=0"
check "package: prints the publish command" "$out" "gh release create v$CURRENT --verify-tag"
check "dist holds the zip, SHA256SUMS and the notes only" "$(ls "$SRC/dist" | tr '\n' ' ')" "SHA256SUMS Sonic-Boom-$CURRENT.zip release-notes.md "
# A section may start with What's New or, for a fix release, with Fixes (0.9.1).
check "notes: this version's changelog section, without its heading" "$(head -1 "$SRC/dist/release-notes.md" | cut -c1-4)" "### "
check "notes: stop before the previous version" "$(grep -c '^## ' "$SRC/dist/release-notes.md")" "0"
check "package: the publish command uses the notes" "$out" "--notes-file dist/release-notes.md"
check "SHA256SUMS matches" "$(cd "$SRC/dist" && shasum -a 256 -c SHA256SUMS 2>&1)" "Sonic-Boom-$CURRENT.zip: OK"
mkdir -p "$TMP/unzipped"; ditto -x -k "$SRC/dist/Sonic-Boom-$CURRENT.zip" "$TMP/unzipped"
check "zip holds just the app" "$(ls "$TMP/unzipped")" "Sonic Boom.app"
U="$TMP/unzipped/Sonic Boom.app"
check "marked as a release copy" "$(/usr/libexec/PlistBuddy -c 'Print :SonicBoomDistribution' "$U/Contents/Info.plist" 2>&1)" "release"
check "arm64 only" "$(lipo -archs "$U/Contents/MacOS/SonicBoom")" "arm64"
check "signature verifies after unzip" "$(codesign --verify --strict --deep "$U" 2>&1 && echo valid)" "valid"
LEAF_A="$(leaf "$U")"
check "designated requirement pins the certificate" "$LEAF_A" "certificate leaf"
cp -R "$SRC/dist" "$TMP/dist-current"

echo "== a v9.9.9 release, and broken variants of it"
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 9.9.9' "$SRC/app/Info.plist"
g commit -qam "release 9.9.9" && g tag -a v9.9.9 -m "Sonic Boom 9.9.9"
out="$(package)"
check "no changelog section: refused" "$out" 'CHANGELOG.md has no section for 9.9.9'
check "no changelog section: builds nothing" "$([[ -e "$SRC/dist/Sonic-Boom-9.9.9.zip" ]] && echo built || echo none)" "none"
printf '## 9.9.9 (test)\n\n### Fixes\n\n- A test release.\n\n' | cat - "$SRC/CHANGELOG.md" > "$TMP/cl" && mv "$TMP/cl" "$SRC/CHANGELOG.md"
g tag -d v9.9.9 && g commit -qam "changelog 9.9.9" && g tag -a v9.9.9 -m "Sonic Boom 9.9.9"
out="$(package)"
check "package 9.9.9: done" "$out" "exit=0"
check "notes for 9.9.9" "$(cat "$SRC/dist/release-notes.md")" "- A test release."
check "same certificate, same requirement across builds" "$(mkdir -p "$TMP/n" && ditto -x -k "$SRC/dist/Sonic-Boom-9.9.9.zip" "$TMP/n" && leaf "$TMP/n/Sonic Boom.app")" "$LEAF_A"
R="$TMP/releases"; mkdir -p "$R"
cp "$SRC/dist/Sonic-Boom-9.9.9.zip" "$R/good.zip"
variant() {  # NAME, then a command run on the app copy
    local name="$1"; shift
    local d="$TMP/v-$name"; mkdir -p "$d"; ditto -x -k "$R/good.zip" "$d"
    "$@" "$d/Sonic Boom.app"
    ditto -c -k --keepParent "$d/Sonic Boom.app" "$R/$name.zip"
}
variant otherkey sign "Sonic Boom Test B"
adhoc() { codesign --force --sign - "$1" >/dev/null 2>&1; }
variant adhoc adhoc
unmark() { /usr/libexec/PlistBuddy -c 'Delete :SonicBoomDistribution' "$1/Contents/Info.plist"; sign "Sonic Boom Test A" "$1"; }
variant unmarked unmark
tamper() { printf 'x' >> "$1/Contents/Resources/AppIcon.icns"; }
variant tampered tamper
mkdir -p "$TMP/two"; ditto -x -k "$R/good.zip" "$TMP/two"; echo hi > "$TMP/two/README.txt"
(cd "$TMP/two" && ditto -c -k . "$R/two.zip")
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
release() {  # JSON NAME, tag, zip file, digest field ("" for none), extra asset JSON
    local digest=""; [[ -n "$4" ]] && digest=", \"digest\": \"sha256:$4\""
    printf '{"tag_name": "%s", "assets": [{"name": "Sonic-Boom-%s.zip", "size": %s, "browser_download_url": "file://%s"%s}%s]}' \
        "$2" "${2#v}" "$(stat -f %z "$3")" "$3" "$digest" "${5:-}" > "$R/$1.json"
}
release current "v$CURRENT" "$R/good.zip" "$(sha "$R/good.zip")"
release good v9.9.9 "$R/good.zip" "$(sha "$R/good.zip")"
release badsum v9.9.9 "$R/good.zip" "$(printf '0%.0s' {1..64})"
release nosum v9.9.9 "$R/good.zip" ""
(cd "$R" && shasum -a 256 good.zip | sed 's/good.zip/Sonic-Boom-9.9.9.zip/' > SHA256SUMS)
release sums v9.9.9 "$R/good.zip" "" ", {\"name\": \"SHA256SUMS\", \"size\": 90, \"browser_download_url\": \"file://$R/SHA256SUMS\"}"
for v in otherkey adhoc unmarked tampered two; do release "$v" v9.9.9 "$R/$v.zip" "$(sha "$R/$v.zip")"; done
cp "$R/good.zip" "$R/wrongver.zip"; release wrongver v9.9.8 "$R/wrongver.zip" "$(sha "$R/wrongver.zip")"
printf '{"tag_name": "v9.9.9", "assets": [{"name": "Sonic-Boom-9.9.9.zip", "size": 1, "browser_download_url": "https://example.com/Sonic-Boom-9.9.9.zip", "digest": "sha256:%s"}]}' \
    "$(sha "$R/good.zip")" > "$R/elsewhere.json"
printf '{"tag_name": "v9.9.9", "assets": []}' > "$R/noasset.json"

echo "== a throwaway install of the $CURRENT release"
h="$TMP/home"; APPS="$TMP/Applications"; mkdir -p "$h/.sonic-boom" "$APPS"
echo '{"engine":"say"}' > "$h/.sonic-boom/settings.json"
ditto -x -k "$TMP/dist-current/Sonic-Boom-$CURRENT.zip" "$APPS"
INSTALLED="$APPS/Sonic Boom.app"
check "installed: $CURRENT" "$(appver "$INSTALLED")" "$CURRENT"
update() {  # JSON NAME
    HOME="$h" PATH=/usr/bin:/bin:/usr/sbin:/sbin SONIC_BOOM_HOME="$h/.sonic-boom" \
        SONIC_BOOM_UPDATE_TEST=1 SONIC_BOOM_RELEASES_URL="file://$R/$1.json" SONIC_BOOM_INSTALL_TEST=1 \
        "$INSTALLED/Contents/MacOS/SonicBoom" --cli --update 2>&1
    echo "exit=$?"
}
unchanged() {  # NAME
    check "$1: app unchanged" "$(appver "$INSTALLED")" "$CURRENT"
    check "$1: no staging folder left" "$(ls -A "$APPS" | tr '\n' ' ')" "Sonic Boom.app "
    check_not "$1: no staging folder left (exact)" "$(ls -A "$APPS")" ".sonic-boom-update."
}

echo "== refusals (nothing changes)"
out="$(update current)"; check "same version: up to date" "$out" "Sonic Boom $CURRENT is up to date."
check "same version: exit 0" "$out" "exit=0"
out="$(update noasset)"; check "no zip in the release" "$out" "the release has no Sonic-Boom-9.9.9.zip"
out="$(update elsewhere)"; check "download from elsewhere: refused" "$out" "isn't from Sonic Boom's GitHub releases"
out="$(update badsum)"; check "checksum mismatch: refused" "$out" "doesn't match the release's checksum"
check "checksum mismatch: exit 1" "$out" "exit=1"
out="$(update nosum)"; check "no checksum anywhere: refused" "$out" "lists no checksum"
out="$(update otherkey)"; check "signed with another certificate: refused" "$out" "signature isn't Sonic Boom's"
out="$(update adhoc)"; check "ad-hoc signed: refused" "$out" "signature isn't Sonic Boom's"
out="$(update tampered)"; check "changed after signing: refused" "$out" "signature isn't Sonic Boom's"
out="$(update unmarked)"; check "not marked as a release: refused" "$out" "isn't a release build"
out="$(update two)"; check "extra files in the zip: refused" "$out" "doesn't contain Sonic Boom"
out="$(update wrongver)"; check "tag and app version disagree: refused" "$out" "says it is version 9.9.9"
unchanged "after the refusals"
chmod a-w "$APPS"
out="$(update good)"; check "read-only Applications folder: refused" "$out" "your account can't change"
chmod u+w "$APPS"
unchanged "after the read-only refusal"

echo "== the update (SHA256SUMS fallback)"
out="$(update sums)"
check "update: says what it does" "$out" "Downloading Sonic Boom 9.9.9"
check "update: done" "$out" "Updated to 9.9.9."
check "update: exit 0" "$out" "exit=0"
check "updated app: 9.9.9" "$(appver "$INSTALLED")" "9.9.9"
check "updated app: still a release copy" "$(/usr/libexec/PlistBuddy -c 'Print :SonicBoomDistribution' "$INSTALLED/Contents/Info.plist" 2>&1)" "release"
check "updated app: signature valid" "$(codesign --verify --strict --deep "$INSTALLED" 2>&1 && echo valid)" "valid"
check "updated app: same certificate" "$(leaf "$INSTALLED")" "$LEAF_A"
check "no staging folder or old copy left" "$(ls -A "$APPS" | tr '\n' ' ')" "Sonic Boom.app "
check "settings kept" "$(cat "$h/.sonic-boom/settings.json")" '"engine":"say"'
out="$(update good)"; check "again: up to date" "$out" "Sonic Boom 9.9.9 is up to date."

echo "== a self-built copy keeps the source update"
out="$(HOME="$h" SONIC_BOOM_UPDATE_TEST=1 SONIC_BOOM_RELEASES_URL="file://$R/good.json" "$SRC/build/Sonic Boom.app/Contents/MacOS/SonicBoom" --cli --update 2>&1; echo "exit=$?")"
check "a build folder (source) copy: sent to install.sh's path" "$out" "updates an installed Sonic Boom"

echo
echo "$pass passed, $fail failed"
[[ $fail -eq 0 ]]
