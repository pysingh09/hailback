# Hailback

**Answer your terminal AI agents from anywhere.**

![Demo: a Claude Code chat needs approval, you tap Yes, the test run shows live with its output, and the agent reports all tests passing](docs/screenshots/demo.gif)

See every AI coding agent running in your Mac's Terminal tabs on one page, and answer them from your
desktop browser or your phone.

- **Chats for every tab:** Claude Code, Codex CLI, Gemini CLI, Cursor CLI, Antigravity, Copilot CLI, OpenCode,
  Aider and more (or a plain shell), each shown as *Needs you*, *Working* or *Idle*. Started through an alias
  or wrapper works too; add your own with config `agent_programs`.
- **Reply from anywhere:** what you type is sent into that Terminal tab. Messages sent while an agent is
  busy wait in a queue.
- **Approve with a tap:** permission prompts and menus become buttons.
- **See what the terminal sees:** every step with its command and output, edits as diffs, and the agent's
  to-do list. You can also turn on a live copy of the Terminal tab while an agent works.
  For chats started in tmux, a Terminal view mirrors the real terminal exactly: you type straight into it,
  scroll it with the wheel or a finger, and add voice or files from a small floating button.
- **Get pinged when you're away:** push notifications to your phone (installable web app) or via ntfy.
  You choose what notifies you (needs approval, needs an answer, finished), the hours, and how long
  you're away before it goes to the phone.
- **Make it yours:** rename any chat, pin, mute or archive it, and pick the sounds and their volume.
- **The agent's status line:** under the reply box, the line the agent shows under its input in the terminal
  (Codex: model and folder; Claude Code: mode or your statusline), kept up to date.
- **Talk instead of typing:** the mic stays next to Stop while an agent works, so you can dictate the next
  instruction; it's queued until the agent is ready.
- **Optional extras:** voice messages transcribed on your Mac (Whisper), file uploads, slash commands,
  shell chats with Tab completion (also for interactive prompts like `python`, `psql`, `mysql`, `sqlite3`,
  `sqlplus` or a Django shell: multi-line input is typed line by line), and remote access via Tailscale or Cloudflare with device pairing.

It's one small Python server and one HTML page. It needs no account and no cloud service, and nothing
leaves your Mac unless you turn on remote access or push.

> **Status:** early. Full control on macOS (Terminal.app) and Windows (early); read-only with notifications on Linux. See [Platform support](#platform-support).
> Feedback is very welcome: please open an issue.

**Mac app:** a native app (no webview) with the chat list and each chat as a real terminal is in [`macos/`](macos/README.md). Build it with `macos/build-app.sh --install`. An iPhone app you install yourself from Xcode (no App Store) is in [`ios/`](ios/README.md).

## What it looks like

*All screenshots use made-up demo data ([`tools/screenshots.py`](tools/screenshots.py) regenerates them).*

![Hailback on a desktop browser with the phone app in front: Claude Code asks for permission to run the test suite, with Yes / No buttons](docs/screenshots/hero.png)

**Desktop: every agent on one board**, grouped by *Needs you*, *Working* and *Idle*. Approve, answer and
reply right from the card.

![Board view: three columns. Needs you holds a permission request, a multiple-choice question and a quick reply; Working shows Claude Code, Codex and a shell dev server; Idle shows finished sessions](docs/screenshots/desktop-board.png)

**On your phone**, it works like a chat app: a list of chats with unread counts, then a conversation
with tap-to-approve buttons.

| Chats | Permission prompt | Claude asks a question | Shell tab |
|:---:|:---:|:---:|:---:|
| ![Chat list with status, badges and a pinned P1 chat](docs/screenshots/phone-chats.png) | ![Conversation ending in "Claude wants permission to run" with Yes / No](docs/screenshots/phone-approval.png) | ![Multiple-choice question rendered as buttons](docs/screenshots/phone-question.png) | ![Shell chat: command history, live dev-server output and a terminal prompt](docs/screenshots/phone-shell.png) |

### How it works

```
 Terminal tabs on your Mac         Hailback                       You
 (claude, codex, gemini,     ──▶   python3 server.py       ──▶   desktop browser
  aider, zsh, bash)          ◀──   on 127.0.0.1:7788       ◀──   phone app (Tailscale,
                                         │                        or Cloudflare)
                                         └──▶ push (Web Push / ntfy) ──▶ your phone
```

1. It reads the status files and transcripts the agents already write (`~/.claude/`, `~/.codex/`) and asks
   Terminal which tab runs what.
2. It works out each session's state: working, needs approval, needs you, or idle.
3. When you reply, approve or press a key, it types into that Terminal tab, as if you were at the keyboard.
4. If something needs you while you're away from the computer, it pushes a notification to your phone.

## Platform support

Hailback runs on the computer where your agents run; you use it from any browser, or the installable app on
your phone. CI starts it on macOS, Linux and Windows on every change.

| | macOS | Windows (early) | Linux |
|---|---|---|---|
| Sessions, status, history, phone app, push notifications, voice | ✅ | ✅ | ✅ |
| Reply, approve, menus as buttons, keys, Stop, Ctrl-C | ✅ Terminal.app, and tmux | ✅ Windows Terminal and console windows | ✅ in tmux |
| Other agents' tabs (Codex, Gemini, Cursor…, shells) | ✅ | ✅ | ✅ in tmux |
| New chat | ✅ a Terminal tab, or tmux | ✅ Windows Terminal | ✅ a tmux session (`tmux attach` to see it) |
| Exact live terminal (real colours) | ✅ for agents in tmux | ❌ (plain text) | ✅ in tmux |
| Away detection (alerts follow you to the phone) | ✅ | ✅ | ✅ with `xprintidle` (X11), else always counted as away |
| Start at login | launchd | `windows\install-service.ps1` | a systemd user unit (by hand) |

**tmux** gives the most: Hailback reads the pane's exact screen with its real colours, and types and presses keys
through tmux, which also works while the screen is locked and needs no Accessibility permission. Any agent you run
inside tmux is picked up automatically, and when tmux is installed New chat starts new chats there by default (on a
Mac it also opens a Terminal tab showing the session; Settings → Chats → *New chats open in* switches to a plain tab). On Linux, tmux is how Hailback controls terminals. iTerm2 isn't
supported yet.

## Requirements

- macOS with **Terminal.app** (optionally tmux), Windows 10/11 with Windows Terminal (see below), or Linux with tmux
- **Python 3.9+**. The one that comes with macOS (`/usr/bin/python3`) is enough for the core.
- At least one agent CLI, e.g. [Claude Code](https://docs.claude.com/en/docs/claude-code) or Codex

## Quick start

```bash
git clone git@github.com:pysingh09/hailback.git
cd hailback
python3 server.py            # then open http://127.0.0.1:7788
```

The first time it talks to Terminal, macOS asks whether it may control Terminal: click **Allow**.
That's how it reads tab titles and types your replies.

### Keep it running in the background

```bash
./launchd/install.sh             # starts at login, restarts if it stops
./launchd/install.sh uninstall
```

Use `DASH_PYTHON=/path/to/python3 ./launchd/install.sh` to choose the Python (for example one that has
`cryptography`, for app push).

### Updating

```bash
cd hailback && git pull
launchctl kickstart -k gui/$(id -u)/local.hailback   # if you installed the background service
```

Your settings, chats and keys are stored outside this folder, so updating never touches them.

### Windows (early)

Windows 10/11 with [Windows Terminal](https://aka.ms/terminal) and Python 3.9+ from python.org:

```powershell
git clone https://github.com/pysingh09/hailback.git; cd hailback
python server.py        # then open http://127.0.0.1:7788
```

Every console tab is listed, like on the Mac: Claude Code sessions (reply, approve, menus, Stop, New chat),
Codex, Gemini, Cursor and the other agent CLIs, and shells running a command. It types into each console directly, so no window has
to be in front. To start it whenever you sign in (and restart it if it stops), run once:

```powershell
.\windows\install-service.ps1            # add -Tunnel for the Cloudflare Tunnel (windows\run-tunnel.ps1)
.\windows\install-service.ps1 -Uninstall
```

Agents can raise the "Needs your computer" flag with `bin\needs-mac.cmd "<reason>"`.
Windows is new: reports in [issues](https://github.com/pysingh09/hailback/issues) are very welcome.

### Permissions

| Feature | macOS permission |
|---|---|
| Read tabs, type replies | Automation → Terminal (asked on first use) |
| Stop (Esc), New tab (Cmd‑T), Screen + keys | Accessibility, for the Python that runs the server |

## Optional features

Settings live in a private config file, `~/.config/hailback/config.json` (or the path in
`DASH_CONFIG`). Start from [`config.example.json`](config.example.json). Every key is optional.

| Feature | What to install | Config keys |
|---|---|---|
| **Phone and remote access** | Tailscale or cloudflared | see [docs/ACCESS.md](docs/ACCESS.md) |
| **Push to the installed web app** | `pip install cryptography` for the server's Python, plus HTTPS access | none (turn it on in Settings) |
| **Push via ntfy** | the [ntfy](https://ntfy.sh) app on your phone | `ntfy_topic` (long and random), `ntfy_server`, `push_hours` |
| **Voice messages** | `brew install ffmpeg whisper-cpp`, a Whisper model, and `whisper-server` running | `whisper_url`, `ffmpeg`, `voice_vocabulary` |
| **New chat's agents** | the agent CLIs installed on the computer (up to 4, recently used first) + Terminal (PowerShell on Windows) | `agents`: `[{"name": "...", "command": "..."}]` sets a launch command (e.g. a wrapper) or adds an agent of your own |
| **List idle shell tabs** | none | `show_idle_shells` |

`push_hours` is in local time: outside it, pushes wait (urgent P0 ones still go through).

### Flag "needs you at the Mac"

`bin/needs-mac "<what to do>"` marks the current agent session as blocked on something only you can do at
the computer. The phone shows a reminder, and it clears when you reply. Agents can call it from their
instructions.

## Where things are stored

| What | Where |
|---|---|
| Local install identity seed | `~/.claude/dashboard-token` (created on first run, mode 600) |
| App state: pins, mutes, queue, paired devices, push subscriptions | `~/.claude/dashboard-state.json` |
| Uploads | `~/.claude/dashboard-uploads/` |
| Your config | `~/.config/hailback/config.json` |

The dashboard reads agent transcripts and status files (`~/.claude/`, `~/.codex/`). It never changes them,
apart from the permission rules you edit in the Permissions panel.

## Security

The dashboard can type commands into your terminals, so access to it equals access to your Mac. It listens
on 127.0.0.1 only by default. Read [SECURITY.md](SECURITY.md) before turning on remote access.

## Roadmap

[docs/ROADMAP.md](docs/ROADMAP.md): iTerm2 and tmux support, more agent providers, Linux.

## License

[MIT](LICENSE)

Hailback is an independent project. It is not affiliated with, endorsed by, or sponsored by Anthropic,
OpenAI, Google, Anysphere, GitHub or any other agent's maker. Claude, Claude Code, Codex, Gemini, Cursor, Copilot
and the other tools named are trademarks of their respective owners and are
named here only to say which tools Hailback works with.
