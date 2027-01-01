# Changelog

What's new in each version of Sonic Boom, newest first. Downloads are on the
[Releases](https://github.com/frank1ebaby/SonicBoom/releases) page; Sonic Boom shows the same notes
in **Settings ▸ About**.

## 0.12.1 (2027-01-01)

### What's New

- **General** is now the first page in Settings, with four new choices. The defaults are how it
  worked before, and **Restore Defaults** brings them back.
- **Longest message:** any number of characters you like, up to 40,000. The default stays 800.
- **Speaking at once:** from 1 to 10 agents. The default stays 10.
- **Use the macOS voice when a cloud voice fails:** on, as before, or off.
- **Open at login:** Sonic Boom starts in the menu bar, ready for your agents.
- **Mute one agent:** start an agent with its own session ID, `BOOM_SESSION=<id>`, and
  `boom --mute --session <id>` silences only that one, until you unmute it. While any are muted, the
  window says how many, with an **Unmute All** button.
- **Session IDs also tell agents apart.** Two agents with the same name no longer interrupt each
  other, and `boom --stop --session <id>` stops just one.
- `boom --status` says who is speaking, not only how many.
- For other programs: `boom --engines` lists the engines, and `--json` with `--engines` or `--status`
  gives the answer as JSON.

### Fixes

- After a crash or Force Quit with only Settings open, Sonic Boom could start without its window and
  not bring it back.
- Text typed in the window stays there if it can't be spoken because of Mute, or because too many are
  speaking.
- The character counter no longer counts markdown, which isn't read.

## 0.11.0 (2026-12-31)

### What's New

- **A new app icon:** a chat bubble going "boom", with sound bars for a face.
- **Sonic Boom lives in the menu bar.** Its icon bounces while anyone speaks, rests when idle, and
  has a slash when muted. Its menu shows the engine, the voice and which agent is speaking, with a
  **Stop** button and a **Mute** switch.
- **Closing the window no longer quits Sonic Boom**, so `boom` keeps answering right away. To bring
  the window back, use the menu bar icon or click Sonic Boom in the Dock.
- **A new Settings window:** the pages are in a sidebar, and the window keeps one size. The new
  **About** page has the version, updates, release notes, and where to report a bug.

## 0.10.1 (2026-12-25)

### What's New

- **Several agents can speak at once**, up to 10. A new message now interrupts only the same agent's
  older one, instead of whoever is speaking. **Stop** and **Mute** still silence everyone.
- Sonic Boom tells agents apart by itself. If it mixes two up, name them: `boom --from jarvis "…"`.
- `boom --stop --from jarvis` stops only that agent; the others keep talking.
- **Recent** shows which agent sent a message, and `boom --status` shows how many are speaking.
- A saved ElevenLabs voice says **Not checked** until ElevenLabs confirms it or it has spoken, and
  **Not found** if ElevenLabs doesn't have it.

### Fixes

- The arrow keys reach every voice in the window's **Voice** list. They used to stop at the second.
- If a new Terminal window wouldn't find `boom`, Sonic Boom now says so and shows the command to
  run, also when it was opened from a terminal or by an agent. The advice goes away once followed.
- In Settings, a test's result no longer appears under a model or key chosen after it started, and
  an older test no longer replaces a newer one's result.
- The FAQ links the official guides for setting up spoken replies in Claude Code and Codex.

## 0.9.1 (2026-12-20)

### Fixes

- The older Doubao engine is now called **Doubao (legacy)** instead of "Doubao (2.0)", which read
  like the newer one. It's for the older 2.0 and 1.0 voices; **Doubao** is the one to use for 3.0
  voices. In Settings, its test button is **Test Legacy**. `boom --tts cloud` is unchanged.
- Adding an ElevenLabs voice with a key that can't read voices now says to give the key
  **Voices: Read** access, instead of saying the key wasn't accepted.
- The README encourages a separate API key just for Sonic Boom, with necessary access only.
- Fixed a crash when an agent using computer use read Settings ▸ TTS API Providers after
  switching tabs.
- While an alert is open (an update, or the boom offer), `boom` keeps working instead of timing out.
- When a cloud voice fails on Chinese text, the macOS fallback now reads it in a Chinese voice
  instead of staying silent.
- Compact and Pin opens at its compact size again, not the full window's.
- Switching the ElevenLabs model clears the old test result, and the result names the model tested.
- Removing a saved voice clears the "already saved" warning for it.
- An ElevenLabs voice that couldn't be checked is saved with a note saying so.
- Update fixes: `boom --status` no longer uses up the one-time update notice; messages point to
  Settings ▸ Updates; the daily-check switch shows off when `SONIC_BOOM_NO_UPDATE_CHECK` is set;
  the window's bar says **Skip This Version** and the alert says **Not Now**; release notes for a
  newer version trigger a fresh check.
- If `boom` points at a copy of Sonic Boom that was moved away, Settings says so and the app
  repairs the link when it opens.

## 0.9.0 (2026-12-20)

### What's New

- **ElevenLabs**: a new engine, **ElevenLabs** (`boom --tts elevenlabs`), with your own
  ElevenLabs API key; the free tier works. Pick **Flash v2.5** (fastest, half the price) or
  **Multilingual v2** in Settings. Default voice: Bella.
- **Voices have names.** The window, Recent, Settings and `boom --status` show "Bella" or "Vivi"
  instead of long voice IDs. Name your saved voices in **Settings ▸ Voices**; ElevenLabs voices
  are named for you. `boom --tone` takes a name too.
- Shorter engine names: **Doubao**, **Doubao (2.0)**, **DeepSeek** and **ElevenLabs** (no more
  "cloud"). `boom --tts` names are unchanged.

## 0.8.0 (2026-12-20)

### What's New

- Doubao's Seed-TTS 3.0 voices: **Doubao cloud** now uses them. Default voice:
  `multi_female_tuanzi_v3_uranus_bigtts`.
- The previous Doubao engine is now **Doubao cloud (2.0)**, for 2.0 and 1.0 voices. If you use it
  today, nothing changes: your engine and voice stay as they are.
- One Doubao API key works for both. Settings has **Test 3.0** and **Test 2.0**.
- `boom --tts doubao` picks the 3.0 engine; `boom --tts cloud` still means 2.0.
- **Settings ▸ Updates** shows the notes of the latest releases, and the update alert has
  **What's New**.

### Fixes

- New installs start on the macOS built-in voice, which needs no key; pick a cloud engine once
  you've added one.
- When the macOS voice reads a message because a cloud voice failed, the window says so in orange
  instead of a red "failed", and the status no longer claims the cloud voice is speaking.
- The status returns to "Engine Ready." after **Stop** or `boom --stop`.
- Clearer errors from Doubao: a refused voice says which engine takes it, and a bad key or a
  service not enabled in the Volcengine console says so instead of "connection failed (-1011)".
- **Test** in Settings shows its result beside the button, and **Remove Saved … Key** names the
  provider.
- Recent notes when a message was over 800 characters and only the short notice was read.
- The Voice ID field shows the right voice after switching engines while typing in it.
- macOS voices that macOS lists twice, or with a language added to the name, no longer show as
  "not installed".
- **Compact and Pin** keeps its size after **Expand**.
- A long voice list in **Settings ▸ Voices** scrolls instead of growing off the screen.
- Settings says a key comes "from your shell", which covers `~/.zshenv` as well as `~/.zshrc`.
- The README and FAQ explain the Gatekeeper buttons, the administrator prompts on accounts without
  admin rights, Safari's unzipping, and picking a macOS voice for your language.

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
