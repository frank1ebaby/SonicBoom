#!/usr/bin/env bash
# Install Sonic Boom from GitHub: downloads the latest release's source, builds it on this Mac and
# installs it with that release's own scripts/install.sh.
#
#   curl -fsSL https://raw.githubusercontent.com/frank1ebaby/SonicBoom/main/scripts/get.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/frank1ebaby/SonicBoom/main/scripts/get.sh | bash -s -- --user
#
#   --user   install into ~/Applications instead of /Applications (no admin rights needed)
#
# Needs macOS 13 or later, git and Apple's Command Line Tools (xcode-select --install). Never uses
# sudo. The only thing it deletes is its own temporary folder. Settings and saved keys are kept.
# Everything is inside main(), so a download cut off halfway runs nothing.
set -euo pipefail

main() {
    local repo="https://github.com/frank1ebaby/SonicBoom.git"
    # Test hook (tests/test_get.sh only): a local stand-in repository.
    if [[ "${SONIC_BOOM_UPDATE_TEST:-}" == 1 && -n "${SONIC_BOOM_REPO_URL:-}" ]]; then
        repo="$SONIC_BOOM_REPO_URL"
    fi

    local args=()
    for arg in "$@"; do
        case "$arg" in
            --user) args+=(--user) ;;
            -h|--help) echo "Usage: get.sh [--user]"; return 0 ;;
            *) echo "Usage: get.sh [--user]" >&2; return 2 ;;
        esac
    done

    [[ "$(uname -s)" == Darwin ]] || { echo "Sonic Boom runs on macOS only." >&2; return 1; }
    command -v git >/dev/null 2>&1 && xcode-select -p >/dev/null 2>&1 && command -v swiftc >/dev/null 2>&1 || {
        echo "Sonic Boom is built on this Mac and needs Apple's Command Line Tools." >&2
        echo "Install them with:  xcode-select --install   then run this installer again." >&2
        return 1
    }

    echo "Finding the latest Sonic Boom release…"
    local tags tag
    tags="$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags --refs "$repo" 'v*' </dev/null)" || {
        echo "Couldn't reach $repo. Check your internet connection and try again." >&2
        return 1
    }
    # Plain release tags only (v1.2.3), highest version first; never a -beta or other suffix.
    tag="$(printf '%s\n' "$tags" | sed -n 's#.*refs/tags/\(v[0-9][0-9.]*\)$#\1#p' \
        | { grep -E '^v[0-9]+(\.[0-9]+){0,3}$' || true; } | sed 's/^v//' \
        | sort -t . -k 1,1n -k 2,2n -k 3,3n -k 4,4n | tail -n 1)"
    [[ -n "$tag" ]] || { echo "No Sonic Boom release found in $repo." >&2; return 1; }

    local tmp
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/sonic-boom-get.XXXXXX")" || { echo "Couldn't make a temporary folder." >&2; return 1; }
    [[ -d "$tmp" && "$tmp" == *"/sonic-boom-get."* ]] || { echo "Couldn't make a temporary folder." >&2; return 1; }
    trap 'rm -rf -- "'"$tmp"'"' EXIT

    echo "Downloading Sonic Boom $tag…"
    # Fetch just this tag into an empty repo: `git clone --branch` on an annotated release tag prints
    # a confusing "is not a commit!" warning.
    {
        git -c init.defaultBranch=main init --quiet "$tmp/src" &&
        GIT_TERMINAL_PROMPT=0 git -C "$tmp/src" fetch --quiet --depth 1 -- "$repo" "refs/tags/v$tag:refs/tags/v$tag" &&
        git -C "$tmp/src" -c advice.detachedHead=false checkout --quiet --detach "refs/tags/v$tag"
    } </dev/null || { echo "Couldn't download v$tag." >&2; return 1; }

    local version
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$tmp/src/app/Info.plist" 2>/dev/null || true)"
    if [[ "$version" != "$tag" ]]; then
        echo "Release v$tag says it is version ${version:-unknown}. Nothing was installed." >&2
        return 1
    fi
    [[ -f "$tmp/src/scripts/install.sh" ]] || { echo "Release v$tag has no installer. Nothing was installed." >&2; return 1; }

    echo "Building and installing Sonic Boom $tag (about a minute)…"
    bash "$tmp/src/scripts/install.sh" ${args[@]+"${args[@]}"} </dev/null

    echo
    echo "Sonic Boom $tag is installed. Open it from Applications, or try:  boom \"Hello\""
}

main "$@"
