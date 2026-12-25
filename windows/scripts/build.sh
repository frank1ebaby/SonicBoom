#!/usr/bin/env bash
# Build Sonic Boom for Windows on Linux, macOS or Windows (Git Bash): needs the .NET 10 SDK and NSIS.
#
#   windows/scripts/build.sh            core tests, then dist/Sonic-Boom-Setup-<version>.exe
#   windows/scripts/build.sh --tests    also build the tests that need Windows, to build/ui-tests
#
# Only its own windows/build and windows/dist are ever removed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build" DIST="$ROOT/dist" UPDATE="$ROOT/build/ui-tests/update"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
VERSION="$(sed -n 's:.*<InformationalVersion>\(.*\)</InformationalVersion>.*:\1:p' "$ROOT/Directory.Build.props")"
NUMBERS="$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' "$ROOT/Directory.Build.props")"
[[ "$VERSION" == "$NUMBERS"* && "$NUMBERS" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Odd version in Directory.Build.props" >&2; exit 1; }

publish() { dotnet publish "$ROOT/$1" -c Release -o "$2" -v quiet "${@:3}"; }
native() { if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi; }

# setup OUT VERSION NUMBERS KEY-FILE: both programs with that version and release key, in an installer.
setup() {
    local options=("-p:InformationalVersion=$2" "-p:Version=$3" "-p:ReleaseKey=$(native "$4")") folder extra
    rm -rf -- "$BUILD/app" "$BUILD/boom" "$BUILD/payload"
    publish src/SonicBoom "$BUILD/app" "${options[@]}"
    publish src/boom "$BUILD/boom" "${options[@]}"
    # Each program is one file: Windows 11 has the .NET Framework they use. Anything more is a mistake.
    for folder in app boom; do
        extra="$(find "$BUILD/$folder" -type f ! -name '*.exe' ! -name '*.exe.config')"
        [[ -z "$extra" ]] || { echo "Unexpected files: $extra" >&2; exit 1; }
    done
    mkdir -p "$BUILD/payload/app" "$BUILD/payload/bin" "$(dirname "$1")"
    cp "$BUILD/app/SonicBoom.exe" "$BUILD/payload/app/"
    cp "$BUILD/boom/boom.exe" "$BUILD/payload/bin/"
    tr -d '\r' < "$ROOT/installer/boom.sh" > "$BUILD/payload/bin/boom" # a Unix script needs Unix line endings
    chmod 755 "$BUILD/payload/bin/boom"
    makensis -V2 -DVERSION="$2" -DNUMBERS="$3" -DOUT="$(native "$1")" -DPAYLOAD="$(native "$BUILD/payload")" \
        -DICON="$(native "$ROOT/src/SonicBoom/SonicBoom.ico")" -DKILOBYTES="$(du -sk "$BUILD/payload" | cut -f1)" \
        "$(native "$ROOT/installer/SonicBoom.nsi")"
}

echo "== Core tests"
dotnet run -f net10.0 --project "$ROOT/tests/CoreTests"

TESTS=""
if [[ "${1:-}" == --tests ]]; then
    echo "== Windows tests"
    rm -rf -- "$BUILD/ui-tests"
    # Shares nothing with the installers: at the same time.
    { publish tests/AppTests "$BUILD/ui-tests" -r win-x64 --self-contained && publish tests/CoreTests "$BUILD/ui-tests/core" -f net48; } &
    TESTS=$!
    # Two versions with a throwaway release key, to test a whole update.
    mkdir -p "$UPDATE" "$BUILD/throwaway"
    openssl genrsa -out "$BUILD/throwaway/key.pem" 3072 2>/dev/null
    openssl rsa -in "$BUILD/throwaway/key.pem" -noout -modulus | sed 's/^Modulus=//' > "$BUILD/throwaway/key.txt"
    setup "$UPDATE/old.exe" "$VERSION" "$NUMBERS" "$BUILD/throwaway/key.txt"
    setup "$UPDATE/Sonic-Boom-Setup-99.0.0.exe" 99.0.0 99.0.0 "$BUILD/throwaway/key.txt"
    "$ROOT/scripts/sign.sh" "$UPDATE/Sonic-Boom-Setup-99.0.0.exe" 99.0.0 "$BUILD/throwaway/key.pem"
fi

echo "== Installer $VERSION"
rm -rf -- "$DIST"
SETUP="$DIST/Sonic-Boom-Setup-$VERSION.exe"
setup "$SETUP" "$VERSION" "$NUMBERS" "$ROOT/release-key.txt"
[[ -z "$TESTS" ]] || wait "$TESTS"
echo "Built: ${SETUP#"$ROOT/"} ($(du -h "$SETUP" | cut -f1 | tr -d ' '))"
