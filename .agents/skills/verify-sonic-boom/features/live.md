# Core playback and controls

Use the same fresh build for the window, command line and microphone checks.

## Sub-features

- Window speech, CLI speech, visible status and Recent.
- Mute, compact layout, single-session mute, Stop and Settings.

## How to get to it (user POV)

Open the app, speak from the text box, and send another message with boom. Use the visible controls to manage playback. Use Command-comma to open Settings.

## Driving it with Computer Use and the live runner

Preconditions: start the [live runner](../SKILL.md#launch) in a persistent terminal. Check the printed PID against the launch event. Open the exact temporary .app path with Computer Use. Inspect both the accessibility tree and window screenshot. Send the checkpoint words below to the terminal, one line at a time. Read the prompt after each checkpoint. Use Computer Use for the actual UI actions.

1. **Draft.** Confirm the macOS voice, empty history and ready state. Type “The blue train will arrive at the station in five minutes.” into Text to speak without the quotation marks. Inspect the text and enabled Speak button. Send `draft`.
2. **Speak.** Send `listen`. When the X6-C helper prints READY, immediately click Speak. The 18-second capture must include playback. Check the cleared draft, speaking state, Recent entry, completion and return to ready. Require a passing local transcription and a single successful say log entry.
3. **CLI.** Send `cli`. Inspect the window while the helper runs the same build's boom. For --deepseek expect “春天来了，花园里的花都开了。” via DeepSeek Stella. Otherwise expect “The garden gate is open.” locally. Require a new Voice Check row, spoken status, successful provider log without fallback, and the second microphone match. Compare words in order and distinguish exact text from a match with background speech or punctuation changes.
4. **Mute.** Click Mute. Look for the warning and send `muted`. The runner checks global status and rejection of a CLI message. Switch Mute off, confirm Engine Ready and send `unmuted`.
5. **Layout.** Click Compact and Pin and send `compact`. Verify that only the smaller speech controls remain. Click Expand and send `expanded`. Check the full layout and both history rows. The runner compares dimensions, floating level and saved settings.
6. **Sessions.** Send `session` to mute qa-one. Confirm that the window shows 1 session muted with global mute off. Click Unmute All and send `cleared`. The runner checks that the marker and count clear.
7. **Stop.** Send `start` for a longer local CLI message. While it plays, click Stop speaking. Confirm interrupted in Recent and the idle status. Send `stopped`.
8. **Settings.** Open Settings with Command-comma (super+comma). Check General and visit Voices. Confirm the expected controls and provider choices, then close Settings and check that history survived. Leave the installed command, keys and login items alone. Record what you saw.
9. **Confirm.** Only after reviewing the UI and both audio results, send `core`. Continue directly to [iteration verification](iteration.md).

## Gotchas

- Send `snap` followed by a short observation to save the main window at any step. Capture other windows through Computer Use. Avoid secrets in screenshots or checkpoint notes.
- The active listener needs time to start. If it misses a phrase, record the issue and re-enter the same sentence before retrying listen. If a provider failed, inspect the cause. A fallback does not verify that provider.
- A missed Stop can be repeated from start when prompted. Abort persistent failures. Do not bypass checkpoints or assume visual checks passed from the runner alone.
