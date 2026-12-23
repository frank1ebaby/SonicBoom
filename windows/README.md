# Sonic Boom for Windows

A Windows 11 port of the Mac app in [`app/`](../app): same layout, wording and behaviour, with Windows'
own controls. C# and WPF on the .NET Framework that is part of Windows 11, so the download
holds only our own code. No third-party packages. **Status: 0.1.0-test2, a test build of the risky
parts. Not released.**

| Folder | What's in it |
| :--- | :--- |
| `src/SonicBoom.Core` | Everything without a window: text cleaning, engines, fallback, settings, the `boom` ↔ app socket. Runs, and is tested, on any system |
| `src/SonicBoom` | The window, sound, Windows' built-in voices, saved keys, Compact and Pin |
| `src/boom` | The `boom` command, `boom.exe` |
| `installer` | The installer (NSIS), and `boom` for WSL and Git Bash |
| `tests` | `CoreTests` (any system) and `AppTests` (drives the installed app on Windows) |

## Build and test

Works on Linux, macOS and Windows, with the .NET 10 SDK (only to build and test) and NSIS:

```bash
windows/scripts/build.sh    # core tests, then windows/dist/Sonic-Boom-Setup-<version>.exe
```

The app and `boom` compile `SonicBoom.Core` in, so each is a single file. `Compat.cs` there fills what the
.NET Framework lacks; `Theme.xaml` draws Windows 11's controls, which it doesn't have either.

Every push that changes `windows/` is built, installed and used on GitHub's Windows machines
(`.github/workflows/windows.yml`). It publishes nothing.

## Releases: never "latest"

Every installed Mac copy asks GitHub for this repository's **latest** release. A Windows release there
would break Mac updates. So Windows releases are tagged `windows-v<version>`, are never marked latest,
and the release script must check afterwards that "latest" is still a Mac version.

## Where Windows differs, on purpose

- **Keys** are in Windows Credential Manager, or environment variables (the Mac: Keychain, `~/.zshrc`).
- **Compact and Pin**: Windows has no official way to show a window on every desktop, so the pinned
  window moves to the desktop you switch to.
- **Chinese text with no Chinese voice installed** fails with a message instead of silence.
- **Updates** come from releases only; there is no self-built update route.

## Still to do to match Mac 0.9.1

- [ ] Doubao, Doubao (legacy) and ElevenLabs
- [ ] Settings: providers, saved and named voices, General, Updates with release notes
- [ ] The "?" help beside Voice and Compact and Pin; Windows voices grouped by language
- [ ] Update check, update bar, Update Now and `boom --update`, with signed releases
- [ ] Release script; README and FAQ for Windows users; the `boom` skill's Windows notes
