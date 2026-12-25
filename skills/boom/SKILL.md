---
name: boom
description: Speak text out loud on the user's Mac or Windows PC with Sonic Boom's `boom` command. Use when the user asks you to say something out loud, or to use boom.
---

# boom

`boom` sends text to Sonic Boom, a Mac and Windows app that reads it out loud.

```bash
boom "Hello"                    # speak the arguments
echo "Hello" | boom             # speak stdin as one message
boom --tts deepseek --tone tide "Hello"   # pick the engine and voice for this message
boom --dry-run "**Hello**"      # show the cleaned text; speak nothing
boom --status                   # engine, voice, mute, where the keys come from
boom --mute | --unmute | --stop
boom --help                     # everything else
```

- **Engines** (`--tts`): `say` (the voice built into macOS or Windows), `deepseek`, `elevenlabs`, `doubao` (Doubao,
  3.0 voices) or `cloud` (Doubao (legacy), older 2.0 and 1.0 voices). `--tone` is a voice ID or a voice's name
  (as `boom --status` lists them) for that engine. Without them, the engine and voice chosen in the app are used.
- **Messages** are at most 800 characters. A new message interrupts the one still playing.
- **What to send:** short, plain spoken sentences. `boom` drops markdown, code blocks, links and
  emoji, but text written to be heard sounds much better.
- **Exit codes:** `0` ok, `1` error, `2` usage, `3` muted. Muted is the user's choice: don't retry
  or unmute on your own.
- **Not found?** Sonic Boom or its command isn't installed: the user can install the command from
  Sonic Boom ▸ Settings ▸ General. On Windows, a terminal opened before installing doesn't have it yet.
- **Windows and WSL:** the same command. In PowerShell, use single quotes around text with `$` or quotes.
