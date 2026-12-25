# Sonic Boom

**Make your Skydive talk.**

Sonic Boom is a mini-app that lets your computer-use agents talk to you. An agent types into its
window and presses Enter, and the reply is spoken out loud. It's particularly handy and blazing
fast paired with [Skydive](https://openai.com/index/meet-skydive/).

<img src="docs/app-interface.png" width="656" alt="The Sonic Boom window">

Sonic Boom also comes with a command, `boom`, so harness agents (Claude Code, Codex, Antigravity,
DeepSeek Harness, Hermes) can talk too:

```bash
boom "Morning! I've sorted your inbox and flagged three emails that need a reply."
```

To teach your agent `boom`, give it the skill in [`skills/boom`](skills/boom): download the folder,
or copy it into your agent's skills folder.

## APIs

| Engine | Setup | Cost |
| :--- | :--- | :--- |
| **macOS built-in voice** (`say`) | Works out of the box | Free |
| **DeepSeek** | An API key | Billed by DeepSeek |
| **ElevenLabs**: Flash v2.5 and Multilingual v2 | An API key (the free tier works) | Billed by ElevenLabs |
| **Doubao** (Volcengine): 3.0 voices, and older ones with Doubao (legacy) | An API key | Billed by Volcengine |
| *More providers on the way* | | |

The macOS voice works with no setup. For better voices, Sonic Boom has built-in support for cloud
TTS APIs. These APIs are optimised and field-tested for low latency, with bidirectional
streaming enabled.

**Cloud APIs are billed: they will cost you money.**

You are encouraged to create a separate API key just for Sonic Boom, and where the provider allows
it, grant necessary access only. Revoking it doesn't break any of your other tools, and billing
shows what Sonic Boom used.

## Installation

You need an **Apple Silicon Mac** (M1 or later) with macOS 13 or later.

1. Download `Sonic-Boom-<version>.zip` from the
   [latest release](https://github.com/frank1ebaby/SonicBoom/releases/latest).
2. Open the zip, and drag **Sonic Boom** into your **Applications** folder.
3. Open Sonic Boom from **Applications**. The first time, macOS blocks it: see below.
4. Sonic Boom offers to install the `boom` command. Click **Install**.

### Opening it the first time

Sonic Boom is signed by its author, not through Apple's paid developer program, so macOS blocks
the first launch. You only do this once:

1. Open Sonic Boom. macOS says it can't verify that Sonic Boom is free of malware. Click **Done**,
   the gray button under the blue **Move to Trash**.
2. Open **System Settings ▸ Privacy & Security**, scroll down, and click **Open Anyway** next to
   the message about Sonic Boom.
3. A second alert appears, again with **Move to Trash** in blue. Click **Open Anyway**, the gray
   button under it. Sonic Boom opens.

On an account without admin rights, macOS may ask for an administrator's name and password here,
and again when you move Sonic Boom into Applications.

### On Windows

You need **Windows 11**. The Windows version has the same features, and its own version numbers.

1. Download `Sonic-Boom-Setup-<version>.exe` from the
   [Windows releases](https://github.com/frank1ebaby/SonicBoom/releases?q=windows-v&expanded=true)
   (GitHub's "Latest" is always the Mac version).
2. Open it. Windows may say **"Windows protected your PC"**, because Sonic Boom isn't signed through a
   paid certificate. Click **More info**, then **Run anyway**.
3. Follow the installer. It installs just for you, without admin rights, and includes the `boom`
   command: open a new terminal window to use it. It works in PowerShell, Command Prompt, Git Bash and
   WSL.

The built-in Windows voice works out of the box. Where Windows differs from the Mac, the
[FAQ](docs/FAQ.md#windows) says so.

### Build it yourself

For Windows, see [windows/README.md](windows/README.md). For the Mac, with Apple's Command Line Tools installed (`xcode-select --install`):

```bash
git clone https://github.com/frank1ebaby/SonicBoom.git
cd SonicBoom
scripts/install.sh
```

## Set up a cloud voice

1. Open **Sonic Boom ▸ Settings… ▸ TTS API Providers** (on Windows: the **Settings** button).
2. Paste your API key, then click **Save** and **Test**.
3. Pick the engine and a voice in the main window.

Keys are kept in your macOS Keychain (on Windows: Credential Manager), never in a file.

## Making your agent talk

The general approach is to set up a **stop hook** in your agent harness that sends the agent's
final reply to `boom`, and to tell your agent it's talking, not writing. The FAQ has
[how to set up the hook](docs/FAQ.md#how-do-i-make-my-agent-speak-every-reply) and
[tips on how agents should talk](docs/FAQ.md#how-should-my-agent-talk-when-its-being-heard).

For computer-use agents, tell them to use the Sonic Boom window: type the reply, press Enter.
**Compact and Pin** keeps the window small and always in view.

## More

Updates, uninstalling, privacy and security, and more: see the [FAQ](docs/FAQ.md).

Found a problem or have an idea? [Open an issue](https://github.com/frank1ebaby/SonicBoom/issues).

## License

[MIT](LICENSE)
