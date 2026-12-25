---
name: boom
description: Speak text out loud on the user's Mac with Sonic Boom's `boom` command. Use when the user asks you to say something out loud, or to use boom.
---

# boom

`boom` sends text to Sonic Boom, a Mac app that reads it out loud.

```bash
boom "Hello"                    # speak the arguments
echo "Hello" | boom             # speak stdin as one message
boom --tts deepseek --tone tide "Hello"   # pick the engine and voice for this message
boom --dry-run "**Hello**"      # show the cleaned text; speak nothing
boom --status                   # engine, voice, mute, where the keys come from
boom --mute | --unmute | --stop # for every agent, not only this one
boom --help                     # everything else
```

- **Exit codes:** `0` ok, `1` error, `2` usage, `3` muted.
- **Not found:** Sonic Boom or its `boom` command isn't installed. Tell the user they can install the
  command from Sonic Boom ▸ Settings ▸ General.
