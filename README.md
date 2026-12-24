# Hailback

**Your AI coding agents, one window. Answer them from your Mac, your phone, or anywhere.**

Claude Code wants permission. Codex has a question. A dev server just crashed. Hailback shows every agent
running in your terminals in one place, tells you which ones are waiting on you, and lets you answer with a click.

![The Hailback Mac app: a Claude Code chat asks to run the tests, you click Yes, the tests pass live, and the chat moves from Needs you to Idle](docs/screenshots/mac-app.gif)

- 🟠 **Needs you · 🟢 Working · ⚪ Idle**: every chat sorted by who's waiting on whom.
- ✅ **One-click approvals**: permission prompts, questions and menus become buttons.
- 🖥️ **The real terminal**: each chat as a live terminal you can type into, not a summary.
- 🔔 **Alerts that know where you are**: none for the chat you're looking at; they follow you to the phone when you're away.
- 🎙️ **Talk instead of typing**: dictate replies, transcribed on your Mac by Whisper.
- 🗣️ **Voice control** (Mac app, off by default): "what needs me?", "tell the docs chat to fix the links", "end the finished ones".
  Your speech becomes text on your Mac; Claude, through your own Claude Code login, works out which chat you mean.
- 🔒 **Local-first**: one small Python server on your Mac. No account, no cloud, nothing leaves your Mac unless you turn it on.

Works with **Claude Code, Codex, Gemini CLI, Cursor CLI, Copilot CLI, OpenCode, Aider**, plain shells, and anything
you add yourself.

## Three ways to use it

| | |
|---|---|
| **Mac app** (native, SwiftUI) | The chat list and each chat as a real terminal. Menu bar badge, mic, a Shell or any agent for New chat. [`macos/`](macos/README.md) |
| **iPhone app** (install from Xcode) | Your chats in your pocket over Wi-Fi, Tailscale or Cloudflare. [`ios/`](ios/README.md) |
| **Any browser** | Desktop board, or an installable phone web app with push. Built in, nothing to install. |

<table>
<tr>
<td width="62%"><img src="docs/screenshots/desktop-board.png" alt="Browser board: Needs you, Working and Idle columns with approve and answer buttons on each card"></td>
<td width="19%"><img src="docs/screenshots/phone-approval.png" alt="Phone: Claude wants permission to run, with Yes and No"></td>
<td width="19%"><img src="docs/screenshots/phone-question.png" alt="Phone: a multiple-choice question as buttons"></td>
</tr>
</table>

<sub>All pictures use made-up demo data: [`tools/screenshots.py`](tools/screenshots.py) (browser) and [`tools/demo_server.py`](tools/demo_server.py) (apps).</sub>

## Quick start

```bash
git clone https://github.com/pysingh09/hailback.git
cd hailback
python3 server.py            # open http://127.0.0.1:7788
```

macOS asks once whether it may control Terminal: click **Allow**. That's how it reads your tabs and types your replies.

Then, optionally:

```bash
./launchd/install.sh         # keep it running in the background, start at login
macos/build-app.sh --install # build and install the Mac app
```

Needs Python 3.9+ (the one built into macOS is fine) and at least one agent CLI.

## How it works

```
 Terminal tabs / tmux          Hailback (your Mac)             You
 claude, codex, gemini,  ──▶   python3 server.py        ──▶   Mac app · iPhone · browser
 aider, zsh …            ◀──   127.0.0.1:7788           ◀──   (Wi-Fi, Tailscale, Cloudflare)
```

It reads the status files and transcripts agents already write, works out who needs you, and types your answer
into the right tab as if you were at the keyboard. Agents in **tmux** get the most: exact screens in real colour,
and it keeps working while your screen is locked.

Runs on **macOS** (full), **Windows** (early) and **Linux** (in tmux).

## More

- [Setup](docs/SETUP.md): background service, updates, Windows, permissions, voice messages, voice control, push, config, platform table
- [Remote access](docs/ACCESS.md): phone over Tailscale or Cloudflare, device pairing
- [Terminal view](docs/TERMINAL.md) · [Roadmap](docs/ROADMAP.md) · [Security](SECURITY.md)

> Hailback types into your terminals, so access to it equals access to your Mac. It listens on 127.0.0.1 only
> by default; read [SECURITY.md](SECURITY.md) before turning on remote access.

Early and moving fast: feedback and [issues](https://github.com/pysingh09/hailback/issues) are very welcome.

## License

[MIT](LICENSE)

Hailback is an independent project. It is not affiliated with, endorsed by, or sponsored by Anthropic,
OpenAI, Google, Anysphere, GitHub or any other agent's maker. Claude, Claude Code, Codex, Gemini, Cursor, Copilot
and the other tools named are trademarks of their respective owners and are
named here only to say which tools Hailback works with.
