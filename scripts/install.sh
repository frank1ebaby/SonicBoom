#!/usr/bin/env bash
# Build Sonic Boom, install the app and link the boom command into ~/.local/bin.
#
#   scripts/install.sh          install to /Applications (needs an administrator account)
#   scripts/install.sh --user   install to ~/Applications, just for you
#
# Never uses sudo, and never removes anything that isn't Sonic Boom's: if a different app or a
# different `boom` is in the way, it stops before building or changing anything and says what to do.
# Your settings (~/.sonic-boom) and saved API keys (Keychain) are never touched.
set -euo pipefail

usage() { echo "Usage: scripts/install.sh [--user]"; }
USER_INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --user) USER_INSTALL=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 1 ;;
    esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Every path below is built from $HOME or the apps folder; refuse a missing or odd HOME.
[[ -n "${HOME:-}" && "$HOME" != / && -d "$HOME" ]] || { echo "Not installed: HOME is not a folder." >&2; exit 1; }
BUNDLE_ID="io.github.frank1ebaby.sonic-boom"
OLD_BUNDLE_ID="local.sonic-boom.app"   # before 0.5.0: still counts as ours

# Test mode (tests/test_install.sh, tests/test_update.sh): a stand-in for /Applications, no quitting the
# app, and no rebuild when a build is already there.
TEST=0
SYSTEM_APPS="/Applications"
if [[ "${SONIC_BOOM_INSTALL_TEST:-}" == 1 ]]; then
    TEST=1
    SYSTEM_APPS="${SONIC_BOOM_SYSTEM_APPS:?test mode needs SONIC_BOOM_SYSTEM_APPS}"
fi
USER_APPS="$HOME/Applications"
if ((USER_INSTALL)); then TARGET="$USER_APPS"; OTHER="$SYSTEM_APPS"; else TARGET="$SYSTEM_APPS"; OTHER="$USER_APPS"; fi
APP="$TARGET/Sonic Boom.app"
OTHER_APP="$OTHER/Sonic Boom.app"
CLI="$HOME/.local/bin/boom"

# Paths as people know them: ~/… for anything in the home folder.
show() { if [[ "$1" == "$HOME"/* ]]; then echo "~/${1#"$HOME"/}"; else echo "$1"; fi; }
stop() {
    echo "Not installed: $1" >&2
    echo "Nothing was changed. $2" >&2
    exit 1
}
# True for a real app folder (not a link) whose bundle ID is Sonic Boom's, old or new.
is_ours() {
    [[ -d "$1" && ! -L "$1" ]] || return 1
    local id
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true)"
    [[ "$id" == "$BUNDLE_ID" || "$id" == "$OLD_BUNDLE_ID" ]]
}

# 1. Checks: all before building, and each stops with nothing changed.
if [[ -e "$TARGET" && ! -w "$TARGET" ]]; then
    if ((USER_INSTALL)); then
        stop "your account can't write to $(show "$TARGET")." "Fix that folder's permissions, then run this script again."
    else
        stop "your account can't write to $(show "$TARGET") (installing there needs an administrator account)." \
             "Install just for you with: scripts/install.sh --user (or ask an administrator to run this script)."
    fi
fi
if [[ -e "$APP" || -L "$APP" ]] && ! is_ours "$APP"; then
    stop "a different app is already at $(show "$APP")." "Rename or remove it, then run this script again."
fi
if [[ -L "$CLI" ]]; then
    [[ "$(readlink "$CLI")" == */"Sonic Boom.app/Contents/MacOS/SonicBoom" ]] \
        || stop "a different boom is already at ~/.local/bin/boom (a link to $(readlink "$CLI"))." "Rename or remove it, then run this script again."
elif [[ -e "$CLI" ]]; then
    stop "a different boom is already at ~/.local/bin/boom." "Rename or remove it, then run this script again."
fi

# 2. Build, and quit a running copy so the new build takes over the boom socket.
if ((!TEST)) || [[ ! -d "$ROOT/build/Sonic Boom.app" ]]; then
    "$ROOT/scripts/build.sh"
fi
if ((!TEST)); then
    for id in "$BUNDLE_ID" "$OLD_BUNDLE_ID"; do
        osascript -e "tell application id \"$id\" to quit" >/dev/null 2>&1 || true
    done
fi

# 3. Put the new app in place by renaming, so a failed step never leaves a half-deleted app.
mkdir -p "$TARGET" "$HOME/.local/bin"
STAGE="$(mktemp -d "$TARGET/.sonic-boom-install.XXXXXX")"
[[ -d "$STAGE" && "$STAGE" == "$TARGET/.sonic-boom-install."* ]] || { echo "Not installed: couldn't make a staging folder." >&2; exit 1; }
trap 'rm -rf -- "$STAGE"' EXIT          # only ever the staging folder made just above
cp -R "$ROOT/build/Sonic Boom.app" "$STAGE/"
if [[ -e "$APP" ]]; then mv -- "$APP" "$STAGE/previous.app"; fi   # checked above: our own app
if ! mv -- "$STAGE/Sonic Boom.app" "$APP"; then
    if [[ -e "$STAGE/previous.app" ]]; then mv -- "$STAGE/previous.app" "$APP"; fi
    echo "Not installed: couldn't move the new app into $(show "$TARGET"); the previous one is back in place." >&2
    exit 1
fi
echo "Installed: $(show "$APP")"

# 4. The other location.
if is_ours "$OTHER_APP"; then
    if ((USER_INSTALL)); then
        echo "Note: Sonic Boom is also in $(show "$OTHER"). It was left alone, since other accounts on this Mac may use it; boom uses the copy in $(show "$TARGET")."
    elif rm -rf -- "$OTHER_APP"; then   # checked by is_ours: our own older copy
        echo "Removed the older copy: $(show "$OTHER_APP")"
    else
        echo "Note: couldn't remove the older copy at $(show "$OTHER_APP"); remove it in Finder."
    fi
fi

# 5. The boom command.
rm -f -- "$CLI"   # checked above: absent, or our own link
ln -s "$APP/Contents/MacOS/SonicBoom" "$CLI"
echo "Installed: ~/.local/bin/boom -> $(show "$APP")"
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) echo "Note: ~/.local/bin is not on your PATH. To use boom from a shell, run this once and open a new window:"
       echo "  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc" ;;
esac
