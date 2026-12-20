#!/usr/bin/env bash
# Guards against the 0.7.0–0.9.0 accessibility crash: a SwiftUI Text with both
# .textSelection(.enabled) and .accessibilityLabel(...) on the same view made SwiftUI resolve its
# label through itself forever once the Settings tab was shown again. Any accessibility read
# (VoiceOver, a computer-use agent) then overflowed the main thread's stack.
# Checks each modifier chain in app/*.swift; a chain is a run of lines starting with "." below a view.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 -I - "$ROOT"/app/*.swift <<'EOF'
import re, sys

bad = []
checked = 0
for path in sys.argv[1:]:
    lines = open(path, encoding="utf-8").read().split("\n")
    chain = []          # (line number, text) of the current modifier chain
    def close():
        global checked
        mods = " ".join(t for _, t in chain)
        if ".textSelection(" in mods:
            checked += 1
            if ".accessibilityLabel(" in mods:
                bad.append(f"{path.rsplit('/', 1)[-1]}:{chain[0][0]}")
    for n, line in enumerate(lines, 1):
        stripped = line.strip()
        if stripped.startswith("//"):
            continue
        if stripped.startswith("."):
            chain.append((n, stripped))
        else:
            if chain:
                close()
            chain = []
    if chain:
        close()

print(f"selectable texts checked: {checked}")
if checked == 0:
    print("FAIL no .textSelection found: the check isn't reading the sources")
    sys.exit(1)
if bad:
    for b in bad:
        print(f"FAIL selectable text with its own accessibility label: {b}")
    sys.exit(1)
print("ok   no selectable text carries .accessibilityLabel")
EOF
