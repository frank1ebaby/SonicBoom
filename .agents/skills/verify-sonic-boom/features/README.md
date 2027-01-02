# Sonic Boom verification map

Start with [core playback and controls](live.md) on every iteration. Then run [change-specific checks](iteration.md) in the same live instance. Use the native Computer Use interface for the user journey. Keep the terminal session open for evidence collection and the CLI side of the checks.

## Supplemental scripted checks

Run these as needed in a separate instance after the live run. Each command builds and cleans up its own profile.

- [Compact and Pin](compact.md) checks size, level and saved preference.
- [Session muting](sessions.md) covers CLI and window reset paths.
- [Engine discovery](engines.md) compares the table and JSON.
- [Text preview](preview.md) covers command arguments and piped input.

A scripted PASS covers its own checks. Only live mode includes physical audio and the two required passes. Record the feature, entry point, expected result and actual evidence. Keep this map aligned with app changes.
