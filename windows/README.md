# Sonic Boom for Windows

A Windows 11 port of the Mac app in [`app/`](../app): same layout, wording and behaviour, with Windows'
own controls. C# and WPF on the .NET Framework that is part of Windows 11, so the download
holds only our own code. No third-party packages. **Status: complete, being tested. Not released yet.**

| Folder | What's in it |
| :--- | :--- |
| `src/SonicBoom.Core` | Everything without a window: text cleaning, engines, fallback, settings, updates, the `boom` ↔ app socket. Runs, and is tested, on any system |
| `src/SonicBoom` | The window, Settings, sound, Windows' built-in voices, saved keys, Compact and Pin |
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
would break Mac updates. So Windows releases are tagged `windows-v<version>` and never marked latest;
`release.sh` checks before and after publishing that "latest" is a Mac version, and puts it back if not.

**Once, before the first release**, on the maintainer's Mac:

```bash
windows/scripts/make-release-key.sh
```

It makes the private key that signs updates (kept on that Mac, never on GitHub) and writes its public
half to `release-key.txt`, to be committed. Until then every update is refused. Back up the key and its
passphrase: without them, installed copies can't update any more.

**For each release:**

1. Set the version in `Directory.Build.props` (both lines, no suffix), and add its section to
   [CHANGELOG.md](CHANGELOG.md). Merge to `main`.
2. Tag that commit and push the tag. GitHub builds and tests it:

   ```bash
   git tag windows-v0.1.0 && git push origin windows-v0.1.0
   ```

3. When the tests have passed, sign and publish. It downloads the tested installer, asks for the key's
   passphrase, and asks before publishing:

   ```bash
   windows/scripts/release.sh
   ```

## Where Windows differs, on purpose

- **Keys** are in Windows Credential Manager, or environment variables (the Mac: Keychain, `~/.zshrc`).
- **Compact and Pin**: Windows has no official way to show a window on every desktop, so the pinned
  window moves to the desktop you switch to.
- **Chinese text with no Chinese voice installed** fails with a message instead of silence.
- **Updates** come from releases only; there is no self-built update route.

- **Check for Updates…** is in the title bar's menu; the Mac has it in the app menu.
- **The `boom` command** is on PATH from the start; the Mac asks first.

## Keeping up with the Mac

Windows follows the Mac app soon after each release. What it has, and what it still owes:

- [x] Mac 0.9.1: everything
- [ ] Mac 0.10.0: several agents speaking together, and what came with it (see [CHANGELOG.md](../CHANGELOG.md))
