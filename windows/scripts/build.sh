#!/usr/bin/env bash
# Build Sonic Boom for Windows on Linux, macOS or Windows (Git Bash): needs the .NET 10 SDK, NSIS and
# Python 3.
#
#   windows/scripts/build.sh            core tests, then dist/Sonic-Boom-Setup-<version>.exe
#   windows/scripts/build.sh --tests    also publish the Windows UI tests to build/ui-tests
#
# Only its own windows/build and windows/dist are ever removed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build" DIST="$ROOT/dist"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
VERSION="$(sed -n 's:.*<InformationalVersion>\(.*\)</InformationalVersion>.*:\1:p' "$ROOT/Directory.Build.props")"
NUMBERS="$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' "$ROOT/Directory.Build.props")"
[[ "$VERSION" == "$NUMBERS"* && "$NUMBERS" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Odd version in Directory.Build.props" >&2; exit 1; }

echo "== Core tests"
dotnet run --project "$ROOT/tests/CoreTests"

echo "== Publish $VERSION (win-x64, with .NET inside)"
rm -rf -- "$BUILD/app" "$BUILD/boom" "$BUILD/payload" "$DIST"
publish() { dotnet publish "$ROOT/$1" -c Release -r win-x64 --self-contained -p:PublishReadyToRun=true -o "$2" -v quiet; }
publish src/SonicBoom "$BUILD/app"
publish src/boom "$BUILD/boom"

echo "== Assemble"
mkdir -p "$BUILD/payload/bin" "$DIST"
python3 - "$BUILD" "$ROOT/installer/boom.sh" <<'PY'
import filecmp, pathlib, shutil, sys

build = pathlib.Path(sys.argv[1])
app, boom, payload = build / "app", build / "boom", build / "payload"
shutil.copytree(app, payload / "app")
# boom shares the app's .NET files, so every file it needs must be there already, and the same.
own = {"boom.dll", "boom.deps.json", "boom.runtimeconfig.json"}
for file in boom.iterdir():
    if file.name in own:
        shutil.copy2(file, payload / "app")
    elif file.name != "boom.exe" and not (app / file.name).exists():
        sys.exit(f"boom needs {file.name}, which the app doesn't have")
    elif file.name == "SonicBoom.Core.dll" and not filecmp.cmp(file, app / file.name, shallow=False):
        sys.exit("the app and boom were built with different cores")
# boom.exe goes in a folder of its own, the one on PATH, so none of the app's DLLs are. .NET's launcher
# holds the path of the program it starts: point it at ..\app\boom.dll.
launcher = (boom / "boom.exe").read_bytes()
before, after = b"boom.dll".ljust(64, b"\0"), b"..\\app\\boom.dll".ljust(64, b"\0")
if launcher.count(before) != 1:
    sys.exit("couldn't find the path inside boom.exe")
(payload / "bin" / "boom.exe").write_bytes(launcher.replace(before, after))
# The shell launcher must keep Unix line endings.
(payload / "bin" / "boom").write_bytes(pathlib.Path(sys.argv[2]).read_bytes().replace(b"\r\n", b"\n"))
PY

echo "== Installer${1:+ and UI tests}"
UI_TESTS=""
if [[ "${1:-}" == --tests ]]; then
    rm -rf -- "$BUILD/ui-tests"
    publish tests/AppTests "$BUILD/ui-tests" &   # shares nothing with the installer: at the same time
    UI_TESTS=$!
fi
SETUP="$DIST/Sonic-Boom-Setup-$VERSION.exe"
native() { if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
makensis -V2 -DVERSION="$VERSION" -DNUMBERS="$NUMBERS" -DOUT="$(native "$SETUP")" -DPAYLOAD="$(native "$BUILD/payload")" \
    -DICON="$(native "$ROOT/src/SonicBoom/SonicBoom.ico")" -DKILOBYTES="$(du -sk "$BUILD/payload" | cut -f1)" \
    "$(native "$ROOT/installer/SonicBoom.nsi")"
[[ -z "$UI_TESTS" ]] || wait "$UI_TESTS"
echo "Built: ${SETUP#"$ROOT/"} ($(du -h "$SETUP" | cut -f1 | tr -d ' '))"
