# Changelog

What's new in each version of Sonic Boom, newest first. Downloads are on the
[Releases](https://github.com/frank1ebaby/SonicBoom/releases) page; Sonic Boom shows the same notes
in **Settings ▸ Updates**.

## 0.8.0

### What's New

- Doubao's Seed-TTS 3.0 voices: **Doubao cloud** now uses them, and it's the default engine for
  new users. Default voice: `multi_female_tuanzi_v3_uranus_bigtts`.
- The previous Doubao engine is now **Doubao cloud (2.0)**, for 2.0 and 1.0 voices. If you use it
  today, nothing changes: your engine and voice stay as they are.
- One Doubao API key works for both. Settings has **Test 3.0** and **Test 2.0**.
- `boom --tts doubao` picks the 3.0 engine; `boom --tts cloud` still means 2.0.
- **Settings ▸ Updates** shows the notes of the latest releases, and the update alert has
  **What's New**.

### Fixes

- When Doubao cloud refuses a voice (often a 2.0 voice ID), it says to switch to Doubao cloud
  (2.0) instead of just "failed".

## 0.7.0 (2026-12-19)

The first public release.

### What's New

- A signed app for Apple Silicon Macs (macOS 13 or later), downloaded as a zip. No build tools
  needed.
- The window: type and press Enter to hear it. **Compact and Pin** keeps a small window above your
  other apps. **Mute** silences everything. **Recent** shows the last 10 messages.
- Voices: the macOS built-in voice works out of the box; DeepSeek and Doubao cloud voices need an
  API key. If a cloud voice fails, the macOS voice takes over.
- The `boom` command, so agents like Claude Code and Codex can talk. Sonic Boom offers to install
  it the first time you open it.
- API keys are kept in your Keychain, or read from `~/.zshrc`.
- Updates: Sonic Boom checks once a day; **Update Now** downloads the new version, checks it's
  genuine, and restarts.
- A skill in [`skills/boom`](skills/boom) that teaches agents to use `boom`.
