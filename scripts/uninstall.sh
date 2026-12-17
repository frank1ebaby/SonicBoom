#!/usr/bin/env bash
# Remove Sonic Boom.
#
#   scripts/uninstall.sh         remove the app and the boom command; keep settings and saved keys
#   scripts/uninstall.sh --all   also remove ~/.sonic-boom, the saved API keys (Keychain item
#                                "Sonic Boom") and Sonic Boom's files in ~/Library
#
# Only Sonic Boom's own things are removed: an app is removed only if its bundle ID is Sonic Boom's,
# `boom` only if it links into a Sonic Boom.app, and every other path is exact and must be a real
# file or folder, not a link. Never uses sudo. Running it twice is harmless.
set -euo pipefail

usage() { echo "Usage: scripts/uninstall.sh [--all]"; }
ALL=0
for arg in "$@"; do
    case "$arg" in
        --all) ALL=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 1 ;;
    esac
done

# Every path below is built from $HOME or the apps folder; refuse a missing or odd HOME.
[[ -n "${HOME:-}" && "$HOME" != / && -d "$HOME" ]] || { echo "Nothing removed: HOME is not a folder." >&2; exit 1; }
BUNDLE_ID="io.github.frank1ebaby.sonic-boom"
OLD_BUNDLE_ID="local.sonic-boom.app"   # before 0.5.0
KEYCHAIN_SERVICE="Sonic Boom"
KEYCHAIN_HOME="$HOME"   # `security` finds the login keychain through HOME

# Test mode (tests/test_install.sh only): stand-ins for /Applications and the Keychain item, and the
# running app and the preferences service are left alone.
TEST=0
SYSTEM_APPS="/Applications"
if [[ "${SONIC_BOOM_INSTALL_TEST:-}" == 1 ]]; then
    TEST=1
    SYSTEM_APPS="${SONIC_BOOM_SYSTEM_APPS:?test mode needs SONIC_BOOM_SYSTEM_APPS}"
    KEYCHAIN_SERVICE="${SONIC_BOOM_KEYCHAIN_SERVICE:?test mode needs SONIC_BOOM_KEYCHAIN_SERVICE}"
    KEYCHAIN_HOME="${SONIC_BOOM_KEYCHAIN_HOME:?test mode needs SONIC_BOOM_KEYCHAIN_HOME}"
fi
CLI="$HOME/.local/bin/boom"
DATA="$HOME/.sonic-boom"

# Paths as people know them: ~/… for anything in the home folder.
show() { if [[ "$1" == "$HOME"/* ]]; then echo "~/${1#"$HOME"/}"; else echo "$1"; fi; }
# True for a real app folder (not a link) whose bundle ID is Sonic Boom's, old or new.
is_ours() {
    [[ -d "$1" && ! -L "$1" ]] || return 1
    local id
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true)"
    [[ "$id" == "$BUNDLE_ID" || "$id" == "$OLD_BUNDLE_ID" ]]
}
# Removes an exact path if it's a real file or folder; a link there is reported and left alone.
remove_path() {
    if [[ -L "$1" ]]; then
        echo "Left alone: $(show "$1") is a link, not Sonic Boom's own folder."
    elif [[ -e "$1" ]]; then
        rm -rf -- "$1" && echo "Removed: $(show "$1")"
    fi
}

if ((!TEST)); then
    for id in "$BUNDLE_ID" "$OLD_BUNDLE_ID"; do
        osascript -e "tell application id \"$id\" to quit" >/dev/null 2>&1 || true
    done
fi

# The app, in either apps folder.
for dir in "$SYSTEM_APPS" "$HOME/Applications"; do
    app="$dir/Sonic Boom.app"
    if is_ours "$app"; then
        if [[ -w "$dir" ]] && rm -rf -- "$app"; then   # checked by is_ours
            echo "Removed: $(show "$app")"
        else
            echo "Not removed: $(show "$app") (your account can't change $(show "$dir")); remove it in Finder or ask an administrator."
        fi
    elif [[ -e "$app" || -L "$app" ]]; then
        echo "Left alone: $(show "$app") is not Sonic Boom."
    fi
done

# The boom command.
if [[ -L "$CLI" && "$(readlink "$CLI")" == */"Sonic Boom.app/Contents/MacOS/SonicBoom" ]]; then
    rm -f -- "$CLI" && echo "Removed: ~/.local/bin/boom"
elif [[ -e "$CLI" || -L "$CLI" ]]; then
    echo "Left alone: ~/.local/bin/boom is not Sonic Boom's."
fi

if ((!ALL)); then
    echo "Kept: ~/.sonic-boom (settings and speech log) and your saved API keys. Run with --all to remove them too."
    exit 0
fi

# --all: settings, log, saved keys, and Sonic Boom's files in ~/Library.
remove_path "$DATA"
removed_keys=0
for _ in 1 2 3 4 5; do   # one item normally; a few tries in case of duplicates
    HOME="$KEYCHAIN_HOME" security delete-generic-password -s "$KEYCHAIN_SERVICE" -a api-keys >/dev/null 2>&1 || break
    removed_keys=1
done
((removed_keys)) && echo "Removed: saved API keys (Keychain item \"$KEYCHAIN_SERVICE\")"
for id in "$BUNDLE_ID" "$OLD_BUNDLE_ID"; do
    ((TEST)) || defaults delete "$id" >/dev/null 2>&1 || true
    for path in "Caches/$id" "HTTPStorages/$id" "Preferences/$id.plist" "Saved Application State/$id.savedState"; do
        remove_path "$HOME/Library/$path"
    done
done
for path in "Logs/Sonic Boom" "Application Support/Sonic Boom"; do   # from 0.2.0
    remove_path "$HOME/Library/$path"
done
echo "Sonic Boom is fully removed."
