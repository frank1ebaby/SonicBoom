# Engine discovery

List the speech engines that a person or program can request.

## Sub-features
- `list` prints the terminal table.
- `json` returns engine IDs and names for programs.

## How to get to it (user POV)
- Run `boom --engines` or `boom --engines --json`.

## Driving it with verify.py
Preconditions: doctor passes. Provider keys are unnecessary.

- **Launch** with `.agents/skills/verify-sonic-boom/references/verify.py engines`.
- **List** with both commands. Require both to exit 0. Check events.jsonl for matching IDs and names in order, covering doubao, cloud, deepseek, elevenlabs and say.

## Gotchas
- The cloud ID means Doubao (legacy). Listing a provider cannot establish that its key works. Review new providers against the intended public list before changing the expected IDs.
