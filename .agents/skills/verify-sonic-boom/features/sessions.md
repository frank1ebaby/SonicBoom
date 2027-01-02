# Session muting

Silence one sender without muting the app, then release the mute from the terminal or window.

## Sub-features
- `mute-one` rejects further messages from one session.
- `restore-one` clears its mute from the CLI.
- `restore-all` clears muted sessions from the window.

## How to get to it (user POV)
- Run `boom --mute --session QA-One`, then use `boom --unmute --session QA-One` or click Unmute All below the voice controls.

## Driving it with verify.py
Preconditions: no sessions are muted and global mute is off.

- **Launch** with `.agents/skills/verify-sonic-boom/references/verify.py sessions`.
- **Mute** with the command above. Expect 1 session muted, an Unmute All button, a lowercase muted/qa-one marker and mutedSessions equal to 1 in `boom --status --json`. Global mute stays off.
- **Try speaking** with `boom --session qa-one "This should stay silent."`. Require exit 3 and no active speaker.
- **Restore** first by CLI and then repeat the mute and restore with Unmute All. Check muted-cli.png and muted-window.png against the corresponding unmuted images. Each reset removes the marker and button and returns the count to zero.

## Gotchas
- The window watches the mute folder asynchronously. A missing button after the watcher settles is a failure. No microphone claim follows from a refused CLI command.
