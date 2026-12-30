# Frequently asked questions

**Getting started**
- [Why does macOS say it can't verify Sonic Boom?](#why-does-macos-say-it-cant-verify-sonic-boom)
- [I opened it from Downloads and it asks me to move it.](#i-opened-it-from-downloads-and-it-asks-me-to-move-it)
- [I don't have admin rights.](#i-dont-have-admin-rights)
- [Terminal says `boom: command not found`.](#terminal-says-boom-command-not-found)
- [How do I check my download?](#how-do-i-check-my-download)
- [Keychain Access opens Passwords instead.](#keychain-access-opens-passwords-instead)

**Voices and keys**
- [What happens if a cloud voice fails?](#what-happens-if-a-cloud-voice-fails)
- [The macOS voice skips Chinese (or another language).](#the-macos-voice-skips-chinese-or-another-language)
- [Why are there two Doubao engines?](#why-are-there-two-doubao-engines)
- [How do I use ElevenLabs?](#how-do-i-use-elevenlabs)
- [How do I name my voices?](#how-do-i-name-my-voices)
- [Can I keep my keys in `~/.zshrc` instead?](#can-i-keep-my-keys-in-zshrc-instead)
- [Why does macOS ask for my password after an update?](#why-does-macos-ask-for-my-password-after-an-update)

**Using it**
- [What can the window do?](#what-can-the-window-do)
- [What can `boom` do?](#what-can-boom-do)
- [Can several agents speak at once?](#can-several-agents-speak-at-once)
- [How do I make my agent speak every reply?](#how-do-i-make-my-agent-speak-every-reply)
- [How should my agent talk when it's being heard?](#how-should-my-agent-talk-when-its-being-heard)
- [My agent's replies are full of markdown and code. Will that sound odd?](#my-agents-replies-are-full-of-markdown-and-code-will-that-sound-odd)

**Updates, privacy, uninstalling**
- [How do updates work?](#how-do-updates-work)
- [What leaves my Mac?](#what-leaves-my-mac)
- [Where are my keys and settings kept?](#where-are-my-keys-and-settings-kept)
- [Can other programs make Sonic Boom speak?](#can-other-programs-make-sonic-boom-speak)
- [How do I uninstall?](#how-do-i-uninstall)

**For developers**
- [How do I build and test it?](#how-do-i-build-and-test-it)

---

## Getting started

### Why does macOS say it can't verify Sonic Boom?

Sonic Boom is signed by its author rather than through Apple's paid developer program, so macOS
can't check it with Apple. Allow it once: click **Done**, then **System Settings ▸ Privacy &
Security ▸ Open Anyway** (the README has the steps). Updates from inside the app don't ask again.

Prefer Terminal? This removes the download mark, after which it opens normally:

```bash
xattr -dr com.apple.quarantine "/Applications/Sonic Boom.app"
```

### I opened it from Downloads and it asks me to move it.

When an app is opened straight from Downloads, macOS runs it from a hidden temporary copy, where
the `boom` command and updates can't work. Quit it, drag Sonic Boom into **Applications**, and
open it from there.

### I don't have admin rights.

Put Sonic Boom in the **Applications** folder inside your home folder (`~/Applications`; create it
if it isn't there). It works the same, and it can update itself there.

Allowing it the first time (**Open Anyway**) may still ask for an administrator's name and
password, and so does moving it into the main **Applications** folder.

### Terminal says `boom: command not found`.

The `boom` command is a link in `~/.local/bin`. If that folder isn't on your PATH, Sonic Boom shows
this line in **Settings ▸ General**, with a Copy button. Run it once, then open a new Terminal
window:

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
```

The line disappears from Settings once new windows can find `boom`.

If you clicked **Not Now** when Sonic Boom offered the command, install it from **Settings ▸
General**.

### How do I check my download?

You don't have to. If you want to, each release also has a `SHA256SUMS` file. Put it next to the
zip and run `shasum -a 256 -c SHA256SUMS`; it should print `OK`. (Updates from inside the app
check this for you.)

Safari unzips downloads by itself and moves the zip to the Trash. To check it, open the Trash,
right-click the zip and choose **Put Back** first.

### Keychain Access opens Passwords instead.

Newer macOS offers to open the Passwords app when you open Keychain Access. Choose **Open Keychain
Access** to get the old window, then search for **Sonic Boom** to see the saved keys.

## Voices and keys

### What happens if a cloud voice fails?

If a cloud voice fails, or goes quiet for 5 seconds, the message is spoken with the macOS
voice instead, so nothing is lost. The window says so in orange, and Recent shows why the cloud
voice didn't work.

### The macOS voice skips Chinese (or another language).

Each macOS voice reads its own language. **System default** may be an English voice that skips
Chinese words. Pick a voice for the language you send, such as **Tingting** for Chinese, from the
Voice menu with the macOS built-in voice selected. More voices can be added in **System Settings
▸ Accessibility ▸ Spoken Content ▸ System Voice ▸ Manage Voices**.

### Why are there two Doubao engines?

Volcengine's 3.0 voices and its older 2.0 and 1.0 voices use different APIs, and their voice IDs
don't mix. **Doubao** only supports 3.0 voices. To use the older 2.0 and 1.0 voices, switch
the engine to **Doubao (legacy)**. One Doubao API key works for both, and each engine keeps its
own voice list in Settings ▸ Voices.

### How do I use ElevenLabs?

1. Create an API key in your ElevenLabs account (**Developers ▸ API Keys**). If you restrict its
   permissions, allow at least:
   - **Text to Speech: Access**, so Sonic Boom can speak;
   - **Voices: Read**, so Sonic Boom can find your voices and fill in their names when you add
     them. Without it, a voice is saved without a name, and you can type one yourself.
2. Paste it in **Settings ▸ API Providers ▸ ElevenLabs**, click **Save**, then **Test**.
3. Pick **ElevenLabs** in the window. The default voice is **Bella**.

Choose the model in the same Settings block: **Flash v2.5** is the fastest and costs half as
much; **Multilingual v2** sounds richer. Both work with the same voices.

To use another voice, copy its voice ID from ElevenLabs (**My Voices**) and add it in **Settings
▸ Voices**; Sonic Boom gets its name from ElevenLabs. On the free plan, voices from the Voice
Library can't be used through the API, so use your own voices, and the monthly character quota is
small: keep messages short.

**Not checked** beside a saved voice means ElevenLabs hasn't confirmed it yet, for example because
there's no key, or the key can't read voices. It goes away once ElevenLabs finds the voice or the
voice has spoken. **Not found** means ElevenLabs has no voice with that ID for your account.

### How do I name my voices?

Voices show by name instead of ID: built-in ones already have names (Bella, Stella, Tide, 团子
Tuanzi, Vivi). In **Settings ▸ Voices**, type a name when you add a voice, or click a saved voice's
name to change it. ElevenLabs voices are named for you. Names work in `boom --tone` too:
`boom --tts elevenlabs --tone Bella "Hello"`.

### Can I keep my keys in `~/.zshrc` instead?

Yes. Add these, then reopen Sonic Boom:

```bash
export DEEPSEEK_API_KEY="…"
export ELEVENLABS_API_KEY="…"
export DOUBAO_API_KEY="…"
export DOUBAO_RESOURCE_ID="seed-tts-2.0"   # optional
```

Keys saved in Settings take priority over `~/.zshrc`. Settings shows which one is in use.
`~/.zshenv` works too. Sonic Boom reads your shell's settings when it opens, so reopen it after
changing them.

### Why does macOS ask for my password after an update?

Keys saved in Settings live in your Keychain. Because Sonic Boom isn't signed through Apple's
developer program, macOS asks once after each update whether the new version may use them. Enter
your password and click **Always Allow** ("Allow" alone asks again at every launch). Keys in
`~/.zshrc` never ask.

## Using it

### What can the window do?

- **Type and press Enter** to speak. A new message interrupts the one you typed before, not agents
  speaking with `boom`.
- **Compact and Pin** shrinks the window to the text box and keeps it above other windows, on
  every desktop. Apps in full screen cover it.
- **Mute** silences everything, including `boom`, until you unmute.
- **Recent** shows the last 10 messages and which agent sent each, in memory only.
- Messages can be up to 800 characters.

### Why is Sonic Boom still running after I close its window?

So your agents can keep talking. Sonic Boom stays in the menu bar, where its icon shows what it's
doing: the bars bounce while anyone speaks, rest when idle, and a slash means it's muted. Click it to
stop, mute, open the window or Settings, or quit. Clicking Sonic Boom in the Dock also brings the
window back. If macOS **Reduce Motion** is on, the bars don't bounce.

### What can `boom` do?

```bash
boom "Hello"                       # speak
echo "Hello" | boom                # speak what's piped in
boom --tts deepseek --tone Tide "Hello"   # pick the engine and voice (by name or ID)
boom --status                      # engine, voice, mute, where each key comes from
boom --mute | --unmute | --stop    # for everyone
boom --stop --from jarvis          # stop one agent; the others keep talking
boom --help                        # everything else
```

`boom` opens Sonic Boom in the background if it isn't running.

### Can several agents speak at once?

Yes, up to 10. Each agent session has its own voice channel: agents talk over each other, and a new
message interrupts only the same agent's older one. **Stop** and **Mute** silence everyone;
`boom --stop --from jarvis` stops only the agent speaking as `jarvis`.

- **Give each agent its own voice**, so you can tell them apart: `boom --tone Bella "…"`.
- **It works by itself** with Claude Code, Codex and agents in separate terminal tabs. If two agents
  still interrupt each other, name them: `boom --from jarvis "…"`. This can happen with Codex's
  Stop hook in the ChatGPT app, when two conversations share a folder.
- **Agents that type in the window** share its text box, so they do interrupt each other.
- **Cloud voices** may limit how many messages run at once. The provider sets that limit; a message
  over it is spoken with the macOS voice instead.

### How do I make my agent speak every reply?

Use your agent harness's **stop hook** (Claude Code calls it a Stop hook, Codex has `notify`): a
command it runs each time the agent finishes a turn. Have it send the agent's reply to `boom`.

**Speak only the final reply.** While it works, an agent prints a lot along the way: progress
notes for you, or reminders to itself. None of that needs to be heard. The final reply of a turn
is almost always the one meant to tell you something, so that's the one to speak. Claude Code
and Codex hand the hook that final reply directly; elsewhere, take the last reply from the
session's history.

**Where to set it up.** The official guides show where the hook goes and which field holds the
final reply:

- Claude Code: [hooks](https://code.claude.com/docs/en/hooks) (the **Stop** event).
- Codex: [hooks](https://developers.openai.com/codex/hooks) (the **Stop** event), or
  [`notify`](https://developers.openai.com/codex/config-advanced).

Then [tell your agent it's in a conversation](#how-should-my-agent-talk-when-its-being-heard).

### How should my agent talk when it's being heard?

Like a person in a casual conversation, not like a document. A few ideas to put in its
instructions:

- Every reply is read aloud, so use plain spoken sentences, and keep it to a few.
- No markdown: no headings, lists, tables or code blocks.
- Don't say code, commands, file paths, links or emoji; describe what they are instead.
- Do the work first, then say the result. Don't narrate each step.
- Put anything long (reports, research, lists of results) in a file, then say where it is and
  what's in it.

### My agent's replies are full of markdown and code. Will that sound odd?

Less than you'd think: `boom` cleans up what it's given. It drops code blocks, markdown, links,
emoji and other characters that aren't meant to be spoken. Still, tell your agent to reply in
natural, spoken sentences without markdown: a reply written to be heard sounds much better than a
document read aloud.

## Updates, privacy, uninstalling

### How do updates work?

Once a day, Sonic Boom asks GitHub for the latest release. When there's a newer one, the window
shows a short bar, and **Sonic Boom ▸ Check for Updates…** checks right away.

- **Downloaded copy:** click **Update Now** (or run `boom --update`). Sonic Boom downloads the new
  version, checks that it's really from the same author, replaces itself and restarts. If a check
  fails, nothing changes.
- **Built yourself:** run `boom --update`. It builds the new release and installs it in place.

Settings and saved keys are kept. **Settings ▸ About** shows what's new in the latest releases
(also in [CHANGELOG.md](../CHANGELOG.md)), and turns the daily check off.

### What leaves my Mac?

- With a cloud voice, the text you speak goes to that provider (DeepSeek, ElevenLabs, or Volcengine
  for Doubao), so anything an agent reads out is sent too. Adding an ElevenLabs voice asks
  ElevenLabs for its name, and Settings ▸ Voices asks again about any it hasn't confirmed. The macOS
  voice stays on your Mac.
- The daily update check is one request to GitHub, with nothing about you in it.
- Nothing else.

### Where are my keys and settings kept?

- **Keys:** in your Keychain, or read from `~/.zshrc` into memory. Never written to a file or a
  log, and never shown in full.
- **Settings:** in `~/.sonic-boom`, readable only by you. The speech log there records timings
  and results, **never the text**.

### Can other programs make Sonic Boom speak?

Yes: any program running as you can use `boom`, and so can spend your cloud credits. Other user
accounts on the Mac can't. Messages are capped at 800 characters, and **Mute** stops everything.

### How do I uninstall?

**Downloaded copy:**
1. **Settings ▸ General ▸ Remove** next to the `boom` command.
2. Quit Sonic Boom (from its menu bar icon; closing the window isn't enough) and move it to the
   Trash.
3. Optional, to remove everything: the folder `~/.sonic-boom`, and the **Sonic Boom** item in
   Keychain Access (your saved keys; see [Keychain Access opens Passwords instead](#keychain-access-opens-passwords-instead)).

**Built yourself:** run `scripts/uninstall.sh` from the clone (`--all` also removes settings and
saved keys).

## For developers

### How do I build and test it?

```bash
scripts/build.sh               # build/Sonic Boom.app, with swiftc (no Xcode project)
scripts/install.sh             # build and install (--user for ~/Applications)
tests/run_engine_tests.sh      # engine, CLI, socket, update and boom-link tests
tests/test_install.sh          # install.sh and uninstall.sh
tests/test_update.sh           # boom --update for a built copy
tests/test_release.sh          # packaging and updating a release copy
tests/test_shell_env.sh        # reading ~/.zshrc settings
tests/test_accessibility.sh    # a guard for the 0.9.1 accessibility crash
tests/test_voice_list.sh       # picking voices with the arrow keys (shows a window)
tests/test_menu_bar.sh         # the menu bar icon, and closing the window (shows the app)
tests/test_settings.sh         # every Settings page, in one window size (shows the app)
```

Releases are built with `scripts/package.sh`, which signs and zips the tagged version. There are no
third-party dependencies, only Apple's frameworks.
