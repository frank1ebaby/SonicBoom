#!/bin/sh
# `boom` for WSL and Git Bash, installed beside boom.exe (which PowerShell and Command Prompt use).
# Linux shells don't add ".exe" by themselves; this hands everything to the Windows program.
here=$(dirname -- "$(readlink -f -- "$0")")
# Let boom's own variables cross from WSL to Windows.
export WSLENV="${WSLENV:+$WSLENV:}BOOM_TTS:BOOM_TONE"
# Git Bash would otherwise rewrite text that looks like a path ("/done" → "C:/Program Files/…").
export MSYS2_ARG_CONV_EXCL='*'
exec "$here/boom.exe" "$@"
