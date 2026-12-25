#!/usr/bin/env bash
# Sign and publish a Windows release, on the maintainer's Mac. Needs gh (signed in) and the release key
# (make-release-key.sh). Nothing is built here: GitHub builds and tests the tag, and this downloads
# exactly that installer.
#
#   git tag windows-v<version> && git push origin windows-v<version>     then wait for its tests
#   windows/scripts/release.sh
#
# The release is never GitHub's "latest": every Mac copy updates from "latest", so a Windows release
# there would break Mac updates. This checks that before and after publishing.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="$ROOT/dist" REPO="frank1ebaby/SonicBoom"
KEY="${SONIC_BOOM_RELEASE_KEY:-$HOME/.sonic-boom-release/windows-key.pem}"
stop() { echo "Not released: $1" >&2; exit 1; }
value() { sed -n "s:.*<$1>\(.*\)</$1>.*:\1:p" "$ROOT/Directory.Build.props"; }
latest() { gh api "repos/$REPO/releases/latest" --jq .tag_name; }

# 1. Checks
VERSION="$(value InformationalVersion)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$VERSION" == "$(value Version)" ]] || stop "windows/Directory.Build.props says $VERSION, which isn't a release version."
TAG="windows-v$VERSION"
command -v gh >/dev/null || stop "gh isn't installed."
[[ -z "$(git -C "$ROOT" status --porcelain)" ]] || stop "there are uncommitted changes; use a clean checkout of $TAG."
COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
[[ "$(git -C "$ROOT" rev-parse -q --verify "refs/tags/$TAG^{commit}" || true)" == "$COMMIT" ]] || stop "HEAD isn't $TAG. Check out that tag first."
[[ -f "$KEY" ]] || stop "no release key at $KEY (windows/scripts/make-release-key.sh makes it, once)."
PUBLIC="$(grep -v '^#' "$ROOT/release-key.txt" | tr -d '[:space:]')"
[[ -n "$PUBLIC" ]] || stop "windows/release-key.txt has no public key, so nobody could update from this version."
NOTES="$(awk -v v="$VERSION" '/^## / { if (found) exit; if ($2 == v) { found = 1; next } } found { print }' "$ROOT/CHANGELOG.md" | sed -e '/./,$!d')"
[[ -n "${NOTES//[[:space:]]/}" ]] || stop "windows/CHANGELOG.md has no \"## $VERSION\" section."
MAC="$(latest)"
[[ "$MAC" =~ ^v[0-9] ]] || stop "GitHub's latest release is $MAC, not a Mac version. Fix that first: gh release edit <Mac tag> --latest"

# 2. The installer that GitHub built and tested for this tag
RUN="$(gh run list --repo "$REPO" --workflow windows.yml --commit "$COMMIT" --branch "$TAG" --event push --status success --limit 1 --json databaseId --jq '.[0].databaseId // empty')"
[[ -n "$RUN" ]] || stop "GitHub has no finished, passing test run for $TAG yet."
rm -rf -- "$DIST"
gh run download "$RUN" --repo "$REPO" --name Sonic-Boom-Setup --dir "$DIST"
SETUP="$DIST/Sonic-Boom-Setup-$VERSION.exe"
[[ -f "$SETUP" ]] || stop "the test run didn't have Sonic-Boom-Setup-$VERSION.exe."

# 3. Sign, and check that installed copies will accept it
"$ROOT/scripts/sign.sh" "$SETUP" "$VERSION" "$KEY"
SIG="${SETUP%.exe}.sig" CHECK="$DIST/check"
mkdir -p "$CHECK"
# The public key as a file openssl reads: a fixed header, the modulus, the exponent 65537.
printf '%s' "308201A2300D06092A864886F70D01010105000382018F003082018A0282018100${PUBLIC}0203010001" | xxd -r -p > "$CHECK/public.der"
openssl rsa -pubin -inform DER -in "$CHECK/public.der" -out "$CHECK/public.pem" 2>/dev/null || stop "windows/release-key.txt isn't a readable key."
head -3 "$SIG" > "$CHECK/signed"
sed -n 's/^signature: //p' "$SIG" | openssl base64 -d -A > "$CHECK/signature"
openssl dgst -sha256 -verify "$CHECK/public.pem" -signature "$CHECK/signature" "$CHECK/signed" >/dev/null || stop "your key doesn't match windows/release-key.txt."
rm -rf -- "$CHECK"
printf '%s\n' "$NOTES" > "$DIST/release-notes.md"

# 4. Publish
echo
echo "Ready: Sonic Boom $VERSION for Windows, from $COMMIT"
echo "Built and tested: https://github.com/$REPO/actions/runs/$RUN"
echo "GitHub's latest release stays $MAC."
read -r -p "Publish it now? [y/N] " ANSWER
[[ "$ANSWER" == [yY]* ]] || { echo "Not published. The signed files are in windows/dist."; exit 0; }
gh release create "$TAG" --repo "$REPO" --verify-tag --latest=false --title "Sonic Boom for Windows $VERSION" --notes-file "$DIST/release-notes.md" "$SETUP" "$SIG"
NOW="$(latest)"
if [[ "$NOW" != "$MAC" ]]; then
    echo "GitHub made $NOW the latest release: putting $MAC back." >&2
    gh release edit "$MAC" --repo "$REPO" --latest
    [[ "$(latest)" == "$MAC" ]] || { echo "STILL WRONG. Mark $MAC as latest on GitHub now, or Mac updates fail." >&2; exit 1; }
fi
echo "Published. Latest is still $MAC."
