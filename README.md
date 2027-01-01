<div align="center">

<img src="docs/icon.png" width="128" alt="Sonic Boom icon">

# Sonic Boom

**Make your agents talk.**

[**Download**](https://github.com/frank1ebaby/SonicBoom/releases/latest)

</div>

Sonic Boom is a free, open-source mini-app that lets your AI agents talk to you: they send their
reply, and it's spoken out loud. Computer-use agents use its window, and agents that work in a
terminal use its command, `boom`.

## Table of Contents

[How it works](#how-it-works) |
[APIs](#apis) |
[Installation](#installation) |
[Set up a cloud voice](#set-up-a-cloud-voice) |
[Making your agent talk](#making-your-agent-talk) |
[Agent skill](skills/boom) |
[FAQ](docs/FAQ.md) |
[Changelog](CHANGELOG.md) |
[Issues](https://github.com/frank1ebaby/SonicBoom/issues) |
[License](#license)

## How it works

An agent types into the window and presses Enter. It's particularly handy and blazing fast paired
with [Skydive](https://openai.com/index/meet-skydive/).

<img src="docs/app-interface.png" width="656" alt="The Sonic Boom window">

With `boom`, harness agents (Claude Code, Codex, Antigravity, DeepSeek Harness, Hermes) can talk too:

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

### Build it yourself

With Apple's Command Line Tools installed (`xcode-select --install`):

```bash
git clone https://github.com/frank1ebaby/SonicBoom.git
cd SonicBoom
scripts/install.sh
```

## Set up a cloud voice

1. Open **Sonic Boom ▸ Settings… ▸ API Providers**.
2. Paste your API key, then click **Save** and **Test**.
3. Pick the engine and a voice in the main window.

Keys are kept in your macOS Keychain, never in a file.

## Making your agent talk

There are two ways to use `boom`, and one for computer-use agents.

**Speak every reply, with a hook (recommended).** Set up a **stop hook** in your agent harness that
sends the agent's final reply to `boom`. You hear every reply, and the agent doesn't have to remember
anything. This is the most tested approach. The FAQ has
[how to set up the hook](docs/FAQ.md#how-do-i-make-my-agent-speak-every-reply).

**Let the agent decide.** `boom` is an ordinary command, so an agent can call it like any other tool,
whenever it has something to say: a quick update halfway through a long task, or a question it needs
answered. Give it the [skill](skills/boom) so it knows how. This way is less tested, and how often it
talks is up to the agent.

**Computer-use agents** use the Sonic Boom window: type the reply, press Enter. **Compact and Pin**
keeps the window small and always in view.

Several agents can talk at once, and you can
[mute just one of them](docs/FAQ.md#can-i-mute-just-one-agent).

Whichever you choose, tell your agent it's talking, not writing. The FAQ has
[tips on how agents should talk](docs/FAQ.md#how-should-my-agent-talk-when-its-being-heard).

## More

Updates, uninstalling, privacy and security, and more: see the [FAQ](docs/FAQ.md).

Found a problem or have an idea? [Open an issue](https://github.com/frank1ebaby/SonicBoom/issues).

## License

[MIT](LICENSE)
