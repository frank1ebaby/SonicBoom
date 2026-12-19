#!/usr/bin/env bash
# Package a release: build Sonic Boom from the checked-out release tag, mark it as a release copy,
# sign it with the maintainer's certificate and zip it for GitHub Releases.
#
#   scripts/package.sh                       sign with the "Sonic Boom Signing" certificate
#   scripts/package.sh --identity NAME       sign with another code-signing identity
#   scripts/package.sh --keychain PATH       look for the identity in that keychain (tests)
#
# Writes dist/Sonic-Boom-<version>.zip, dist/SHA256SUMS and dist/release-notes.md (the version's
# section of CHANGELOG.md), then prints the command that publishes them. Publishing is a separate
# step. Needs an Apple Silicon Mac, a clean working tree, HEAD exactly at the tag v<version> matching
# app/Info.plist, and a "## <version>" section in CHANGELOG.md. The only thing it deletes is its own dist/.
set -euo pipefail

usage() { echo "Usage: scripts/package.sh [--identity NAME] [--keychain PATH]"; }
IDENTITY="Sonic Boom Signing"
KEYCHAIN=""
while (($#)); do
    case "$1" in
        --identity) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; IDENTITY="$2"; shift 2 ;;
        --keychain) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; KEYCHAIN="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="$ROOT/dist"
stop() { echo "Not packaged: $1" >&2; exit 1; }

# 1. Checks, all before building.
[[ "$(uname -m)" == arm64 ]] || stop "releases are built on an Apple Silicon Mac (this one is $(uname -m))."
command -v swiftc >/dev/null 2>&1 || stop "swiftc not found; install Apple's Command Line Tools (xcode-select --install)."
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/app/Info.plist")"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,3}$ ]] || stop "app/Info.plist has an odd version: $VERSION"
[[ -z "$(git -C "$ROOT" status --porcelain)" ]] || stop "the working tree has uncommitted changes; package from a clean checkout of the tag."
TAGS="$(git -C "$ROOT" tag --points-at HEAD)"
grep -qx "v$VERSION" <<<"$TAGS" || stop "HEAD isn't tagged v$VERSION (app/Info.plist says $VERSION). Check out the release tag first."
FIND=(security find-identity -p codesigning)
[[ -n "$KEYCHAIN" ]] && FIND+=("$KEYCHAIN")
# The release notes: this version's CHANGELOG.md section, from its "## <version>" heading to the
# next "## " heading, without the heading itself.
NOTES="$(awk -v v="$VERSION" '
    /^## / { if (found) exit; split($2, a, " "); if (a[1] == v) { found = 1; next } }
    found { print }' "$ROOT/CHANGELOG.md" 2>/dev/null | sed -e '/./,$!d')"
[[ -n "${NOTES//[[:space:]]/}" ]] || stop "CHANGELOG.md has no section for $VERSION (a \"## $VERSION\" heading)."
"${FIND[@]}" 2>/dev/null | grep -qF "\"$IDENTITY\"" || stop "no code-signing identity named \"$IDENTITY\"$([[ -n "$KEYCHAIN" ]] && echo " in $KEYCHAIN")."

# 2. A fresh dist/ (only this exact folder is ever removed), then build.
[[ "$DIST" == "$ROOT/dist" && -n "$ROOT" ]] || stop "unexpected dist path."
rm -rf -- "$DIST"
mkdir -p "$DIST/stage"
"$ROOT/scripts/build.sh" >/dev/null
APP="$DIST/stage/Sonic Boom.app"
ditto "$ROOT/build/Sonic Boom.app" "$APP"
[[ "$(lipo -archs "$APP/Contents/MacOS/SonicBoom")" == arm64 ]] || stop "the build isn't arm64-only."

# 3. Mark it as a release copy (it updates itself), then sign. Signing comes last: any change to the
#    bundle after it would break the signature.
/usr/libexec/PlistBuddy -c "Add :SonicBoomDistribution string release" "$APP/Contents/Info.plist"
SIGN=(codesign --force --timestamp=none --sign "$IDENTITY")
[[ -n "$KEYCHAIN" ]] && SIGN+=(--keychain "$KEYCHAIN")
"${SIGN[@]}" "$APP" >/dev/null 2>&1 || stop "codesign couldn't sign with \"$IDENTITY\"."
codesign --verify --strict "$APP" || stop "the signed app doesn't verify."
codesign -d -r- "$APP" 2>&1 | grep -q 'certificate leaf' || stop "the signature isn't certificate-based (ad-hoc?)."

# 4. Zip (ditto keeps the signature intact) and checksum.
ZIP="Sonic-Boom-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$DIST/$ZIP"
rm -rf -- "$DIST/stage"
(cd "$DIST" && shasum -a 256 "$ZIP" > SHA256SUMS)
printf '%s\n' "$NOTES" > "$DIST/release-notes.md"

echo "Packaged: dist/$ZIP ($(du -h "$DIST/$ZIP" | cut -f1 | tr -d ' '))"
echo "Signed by: $IDENTITY"
echo "SHA-256: $(cut -d' ' -f1 "$DIST/SHA256SUMS")"
echo
echo "To publish (after review):"
echo "  gh release create v$VERSION --verify-tag --title \"Sonic Boom $VERSION\" --notes-file dist/release-notes.md dist/$ZIP dist/SHA256SUMS"
