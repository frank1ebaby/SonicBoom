#!/usr/bin/env bash
# Builds the app, then compiles and runs tests/EngineTests.swift against the engine sources.
# Silent: mock servers and a silent audio sink; no network, no speakers, no billing.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

"$ROOT/scripts/build.sh" >/dev/null
swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" \
    "$ROOT/tests/EngineTests.swift" "$ROOT"/app/Speech/*.swift "$ROOT/app/IPC.swift" "$ROOT/app/BoomCLI.swift" "$ROOT/app/Caller.swift" "$ROOT/app/Sessions.swift" "$ROOT/app/KeyTests.swift" \
    "$ROOT/app/Home.swift" "$ROOT/app/Settings.swift" "$ROOT/app/Credentials.swift" \
    "$ROOT/app/Updates.swift" "$ROOT/app/BoomUpdate.swift" "$ROOT/app/ShellEnvironment.swift" \
    "$ROOT/app/Distribution.swift" "$ROOT/app/ReleaseUpdate.swift" "$ROOT/app/ReleaseNotes.swift" \
    -o "$OUT/engine-tests"
"$OUT/engine-tests" "$ROOT/build/Sonic Boom.app/Contents/MacOS/SonicBoom"
