#!/usr/bin/env bash
# Regenerate app/AppIcon.icns from the drawing in app/icon/make_icon.swift.
# Run after changing the drawing; build.sh just copies the committed .icns.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/build/icon"
SET="$WORK/AppIcon.iconset"

rm -rf "$WORK"
mkdir -p "$SET"
swift "$ROOT/app/icon/make_icon.swift" "$WORK/icon-1024.png" >/dev/null

for pt in 16 32 128 256 512; do
    sips -z "$pt" "$pt" "$WORK/icon-1024.png" --out "$SET/icon_${pt}x${pt}.png" >/dev/null
    px=$((pt * 2))
    sips -z "$px" "$px" "$WORK/icon-1024.png" --out "$SET/icon_${pt}x${pt}@2x.png" >/dev/null
done

iconutil -c icns "$SET" -o "$ROOT/app/AppIcon.icns"
echo "Wrote: $ROOT/app/AppIcon.icns"
