---
name: verify-sonic-boom
description: Verify every Sonic Boom iteration and release on the Mac using Computer Use. Check core app behavior and real speaker-to-microphone playback first, then exercise the changed behavior and its regression risks.
---

# Verify Sonic Boom

Every iteration needs two passes in order. **First use the real app to check its core behavior. Then use it to test this iteration.** The release report requires both. Read the [feature map](features/README.md) and the [live speech skill](../verify-boom-speech/SKILL.md).

## Launch

Inspect the task, current diff, untracked changes and relevant commits. Identify the build under test and write down the expected behavior of the change. For a fix, identify the reproduction steps. Defer driving that path until the core checks pass.

Use a logged-in Mac with Command Line Tools, Python 3, Accessibility, Screen Recording and microphone access. Check the X6-C input and Mac mini speaker with `system_profiler SPAudioDataType` and Qwen3-ASR with `curl -fsS http://127.0.0.1:8765/health`. Use an authorized live test. Keep volume and mute settings intact.

From the checkout, run this in an interactive terminal (Codex exec_command with tty true and a short yield). Keep the session ID and answer prompts through write_stdin. For this user's authorized DeepSeek Mandarin check use

    .agents/skills/verify-sonic-boom/references/verify.py live --deepseek

For local-only tests use `live` without the flag. That tests English locally on both entry points. Record the lost coverage. A required cloud check stays incomplete if unavailable. The DeepSeek option passes only DEEPSEEK_API_KEY from the provider credentials, in memory, to the temporary app. Never print it.

The runner builds a copy of the checkout's app/ using scripts/build.sh under /tmp, with a fresh SONIC_BOOM_HOME and ZDOTDIR and update checks disabled. It prints the evidence directory, PID and next step. The command named boom for the speech check resolves to this build. Avoid concurrent GUI tests. Match the PID or exact bundle path from events.jsonl before interacting. Leave unrelated copies alone.

## Doctor

The live runner first checks that the launched PID owns the temporary socket, CLI version matches Info.plist, the engine is ready, and the window has the text area and Speak button. For startup diagnosis alone run `.agents/skills/verify-sonic-boom/references/verify.py doctor` in a separate run. Inspect app.log and events.jsonl for errors.

## Drive

1. Follow [core playback and controls](features/live.md) in order. Use **Computer Use on the native app**. Inspect the visible window and menus, click controls, type and press keys, and check the screen after each action. Use the CLI for terminal entry points and check their effects in the app. The runner observes checkpoints. It cannot determine by itself whether the interface was usable. A screenshot, a script pressing buttons, a status code or an automated test suite alone is insufficient.
2. Once core is confirmed, follow [iteration verification](features/iteration.md). Exercise the change and adjacent behavior directly, documenting actual results. For changes limited to the CLI, run the affected commands against the same isolated profile and inspect the related UI. If there is no visible effect, verify the expected absence of changes and the command output. If the change affects audio, repeat microphone verification for that path. Do not count a source build as testing an installer, upgrade or packaged release.
3. Report core and iteration separately. Record failures before retrying, including the exact failing control. Report an unavailable prerequisite as blocked. If a core regression persists, stop and report it. Do not claim shipping readiness with missing checks. This workflow grants no commit, merge or release approval.

## Evidence

The printed .archive/verification/ directory contains the initial and checkpoint screenshots, accessibility JSON, app.log, and events.jsonl with CLI input, outputs, exit codes, audio comparisons and actions. Record the tested revision, changed files and the visual observations in a short report there. Use non-sensitive phrases. The listener discards microphone audio and the live runner omits transcripts containing extra speech from retained comparisons. Report exact and in-order matches distinctly.

Require successful exit, LIVE_PASS, both microphone comparisons, the expected screenshots and a reviewed change-specific result. The live marker records the agent's confirmation of the iteration. It does not prove a human reviewed the app or that unrelated paths work.

## Cleanup

Send `finish` only after the two passes succeed. On failure send `abort` or Ctrl-C. Wait for the runner to exit. It stops only its own child and removes the disposable build and profile. Confirm the PID is gone and the evidence remains. After a forced kill, confirm the PID and socket belong to that run before stopping anything.

## Helpers

- `references/verify.py live` loads references/live.py and the project speech helper. Never invoke the module separately.
- `.agents/skills/verify-sonic-boom/references/verify.py all` runs four supplemental scripted checks. Individual modes are compact, sessions, engines and preview. Their PASS files apply only to automated checks.
- `.agents/skills/verify-sonic-boom/references/window.swift "$PID"` reads window labels and bounds. Its optional button label argument is for scripted checks only. Use Computer Use for all hands-on steps.
