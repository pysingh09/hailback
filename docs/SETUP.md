# Setting up Hailback

Everything beyond the [quick start](../README.md#quick-start): background service, updates, Windows,
permissions, optional features and where things are stored.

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
`DASH_CONFIG`). Start from [`config.example.json`](../config.example.json). Every key is optional.

| Feature | What to install | Config keys |
|---|---|---|
| **Phone and remote access** | Tailscale or cloudflared | see [docs/ACCESS.md](ACCESS.md) |
| **Push to the installed web app** | `pip install cryptography` for the server's Python, plus HTTPS access | none (turn it on in Settings) |
| **Push via ntfy** | the [ntfy](https://ntfy.sh) app on your phone | `ntfy_topic` (long and random), `ntfy_server`, `push_hours` |
| **Voice messages** | `brew install ffmpeg whisper-cpp`, a Whisper model, and `whisper-server` running | `whisper_url`, `ffmpeg`, `voice_vocabulary` |
| **Listen with natural voices** (Mac app) | `./tools/kokoro_setup.sh` (free Kokoro voice model, ~110 MB, runs on this Mac at login) | `tts_url` (default `http://127.0.0.1:8179`) |
| **Voice control** (Mac app) | see [below](#voice-control-mac-app) | `voice_trust`, `main_chat` |
| **New chat's agents** | the agent CLIs installed on the computer (up to 4, recently used first) + Terminal (PowerShell on Windows) | `agents`: `[{"name": "...", "command": "..."}]` sets a launch command (e.g. a wrapper) or adds an agent of your own |
| **List idle shell tabs** | none | `show_idle_shells` |

`push_hours` is in local time: outside it, pushes wait (urgent P0 ones still go through).

### Voice control (Mac app)

Turn it on in the Mac app: Settings → General → **Talk to Hailback with ⌥\`**. macOS then asks for the microphone. How to use it:
[`macos/README.md`](../macos/README.md#voice-control).

It needs:
- **Claude Code**, installed and signed in on this computer. Hailback runs it in the background, with no tools, to work out
  what you mean; this counts towards your Claude usage.
- **Speech to text:** macOS 26 or later uses Apple's recogniser on the Mac (it may download its language model the first time).
  Older Macs use the Whisper server from *Voice messages* above.
- **A voice** (optional): the natural voices above. Without them it uses the Mac's system voice, and you can't talk over an answer.

**What leaves your Mac:** the sound never does. The text of what you said goes to Claude through your own Claude Code login,
with what your open chats are about: names, folders, recent messages and what they are waiting for.

| Config key | What it does |
|---|---|
| `voice_trust` | `true`: your word is enough. Opening, sending, starting, stopping and ending go ahead, and you can stop them by talking, with **Escape** or **Stop**; approvals you clearly ask for do too, after they are read out. It asks only when a mistake would be serious (paying, deleting, publishing) and it isn't sure which chat you mean. Leave it out to be asked every time. Speech can be misheard, and an approval can run a command on your computer. |
| `main_chat` | The folder where the main chat starts (default: your home folder) |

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
| Voice history, only if you turn it on (newest 1,000 entries, text only) | `~/.config/hailback/voice-history.jsonl` |

The dashboard reads agent transcripts and status files (`~/.claude/`, `~/.codex/`). It never changes them,
apart from the permission rules you edit in the Permissions panel.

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
