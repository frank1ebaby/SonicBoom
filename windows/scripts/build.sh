#!/usr/bin/env bash
# Build Sonic Boom for Windows on Linux, macOS or Windows (Git Bash): needs the .NET 10 SDK and NSIS.
#
#   windows/scripts/build.sh            core tests, then dist/Sonic-Boom-Setup-<version>.exe
#   windows/scripts/build.sh --tests    also build the tests that need Windows, to build/ui-tests
#
# Only its own windows/build and windows/dist are ever removed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build" DIST="$ROOT/dist"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
VERSION="$(sed -n 's:.*<InformationalVersion>\(.*\)</InformationalVersion>.*:\1:p' "$ROOT/Directory.Build.props")"
NUMBERS="$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' "$ROOT/Directory.Build.props")"
[[ "$VERSION" == "$NUMBERS"* && "$NUMBERS" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Odd version in Directory.Build.props" >&2; exit 1; }

publish() { dotnet publish "$ROOT/$1" -c Release -o "$2" -v quiet "${@:3}"; }

echo "== Core tests"
dotnet run -f net10.0 --project "$ROOT/tests/CoreTests"

echo "== Build $VERSION"
rm -rf -- "$BUILD/app" "$BUILD/boom" "$BUILD/payload" "$DIST"
publish src/SonicBoom "$BUILD/app"
publish src/boom "$BUILD/boom"
# Each program is one file: Windows 11 has the .NET Framework they use. Anything more is a mistake.
mkdir -p "$BUILD/payload/app" "$BUILD/payload/bin" "$DIST"
for folder in app boom; do
    extra="$(find "$BUILD/$folder" -type f ! -name '*.exe' ! -name '*.exe.config')"
    [[ -z "$extra" ]] || { echo "Unexpected files: $extra" >&2; exit 1; }
done
cp "$BUILD/app/SonicBoom.exe" "$BUILD/payload/app/"
cp "$BUILD/boom/boom.exe" "$BUILD/payload/bin/"
tr -d '\r' < "$ROOT/installer/boom.sh" > "$BUILD/payload/bin/boom" # a Unix script needs Unix line endings
chmod 755 "$BUILD/payload/bin/boom"

echo "== Installer${1:+ and Windows tests}"
TESTS=""
if [[ "${1:-}" == --tests ]]; then
    rm -rf -- "$BUILD/ui-tests"
    # Shares nothing with the installer: at the same time.
    { publish tests/AppTests "$BUILD/ui-tests" -r win-x64 --self-contained && publish tests/CoreTests "$BUILD/ui-tests/core" -f net48; } &
    TESTS=$!
fi
SETUP="$DIST/Sonic-Boom-Setup-$VERSION.exe"
native() { if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
makensis -V2 -DVERSION="$VERSION" -DNUMBERS="$NUMBERS" -DOUT="$(native "$SETUP")" -DPAYLOAD="$(native "$BUILD/payload")" \
    -DICON="$(native "$ROOT/src/SonicBoom/SonicBoom.ico")" -DKILOBYTES="$(du -sk "$BUILD/payload" | cut -f1)" \
    "$(native "$ROOT/installer/SonicBoom.nsi")"
[[ -z "$TESTS" ]] || wait "$TESTS"
echo "Built: ${SETUP#"$ROOT/"} ($(du -h "$SETUP" | cut -f1 | tr -d ' '))"
