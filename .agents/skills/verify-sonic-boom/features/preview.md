# Preview speech text

Inspect what will be read after formatting is stripped, using a terminal argument or a pipe.

## Sub-features
- `argument` accepts a quoted message.
- `pipe` reads the message from standard input.

## How to get to it (user POV)
- Use `boom --dry-run --tts say` with a message or pipe the message to the same command.

## Driving it with verify.py
Preconditions: doctor shows no active speech. Use the fresh profile's default message limit.

- **Launch** with `.agents/skills/verify-sonic-boom/references/verify.py preview`.
- **Pass an argument** with `boom --dry-run --tts say '✅ **Build complete.** See [results](https://example.com).'`.
- **Pipe the same text** with `printf '%s' '✅ **Build complete.** See [results](https://example.com).' | boom --dry-run --tts say`.
- **Check both** in events.jsonl. Each exits 0, prints the cleaned sentence “Build complete. See results.”, leaves profile files byte-for-byte unchanged and shows no active speakers on the next status read.

## Gotchas
- Include the entire sample in quotes to keep shell expansion out of the input. These checks do not prove actual playback or rule out a transient sound between observations.
