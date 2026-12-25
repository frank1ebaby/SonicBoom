#!/usr/bin/env bash
# Once, on the maintainer's Mac: make the key that signs Windows releases.
#
#   windows/scripts/make-release-key.sh
#
# The private key goes to ~/.sonic-boom-release/windows-key.pem, protected by a passphrase you choose.
# It must never be in the repository or on GitHub. Its public half goes to windows/release-key.txt,
# to be committed: every Windows copy has it built in and installs only updates signed with this key.
#
# Keep a backup of the private key and its passphrase. If either is lost, people who have Sonic Boom
# for Windows can't update from inside the app any more and must download a new version by hand.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEY="${SONIC_BOOM_RELEASE_KEY:-$HOME/.sonic-boom-release/windows-key.pem}"
PUBLIC="$ROOT/release-key.txt"
stop() { echo "No key made: $1" >&2; exit 1; }

[[ ! -e "$KEY" ]] || stop "there is one already at $KEY."
[[ -z "$(grep -v '^#' "$PUBLIC" | tr -d '[:space:]')" ]] || stop "windows/release-key.txt already has a public key. Replacing it would cut off everyone who has that version."

mkdir -p "$(dirname "$KEY")"
chmod 700 "$(dirname "$KEY")"
echo "Choose a passphrase for the key (you'll type it for every Windows release)."
(umask 077 && openssl genrsa -aes256 -out "$KEY" 3072) || { rm -f "$KEY"; stop "openssl couldn't make it."; }
echo "Once more, to write its public half:"
MODULUS="$(openssl rsa -in "$KEY" -noout -modulus | sed 's/^Modulus=//')"
[[ "$MODULUS" =~ ^[0-9A-F]{768}$ ]] || { rm -f "$KEY"; stop "couldn't read it back."; }
echo "$MODULUS" >> "$PUBLIC"
echo
echo "Private key: $KEY   (back it up, with its passphrase)"
echo "Public key:  windows/release-key.txt   (commit this)"
