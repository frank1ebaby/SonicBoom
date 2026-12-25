#!/usr/bin/env bash
# Sign a Windows installer: writes the .sig beside it that Sonic Boom checks before updating itself
# (src/SonicBoom.Core/ReleaseUpdate.cs). Used by release.sh and the tests; needs only openssl.
#
#   windows/scripts/sign.sh <installer.exe> <version> <private-key.pem>
set -euo pipefail

[[ $# -eq 3 && -f "$1" && -f "$3" ]] || { echo "Usage: windows/scripts/sign.sh <installer.exe> <version> <private-key.pem>" >&2; exit 2; }
HASH="$(openssl dgst -sha256 -r "$1" | cut -d' ' -f1)"
[[ "$HASH" =~ ^[0-9a-f]{64}$ ]] || { echo "Couldn't hash $1" >&2; exit 1; }
LINES="Sonic Boom for Windows
version: $2
sha256: $HASH
"
# The key's passphrase, if it has one, is asked for by openssl itself.
SIGNATURE="$(printf '%s' "$LINES" | openssl dgst -sha256 -sign "$3" | openssl base64 -A)"
[[ ${#SIGNATURE} -ge 512 ]] || { echo "Couldn't sign with $3" >&2; exit 1; }
printf '%ssignature: %s\n' "$LINES" "$SIGNATURE" > "${1%.exe}.sig"
echo "Signed: ${1%.exe}.sig"
