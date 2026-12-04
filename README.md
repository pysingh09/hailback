# Hailback

**Answer your terminal AI agents from anywhere.**

See every AI coding agent running in your Mac's Terminal tabs on one page, and answer them from your
desktop browser or your phone.

- **Chats for every tab:** Claude Code, Codex CLI, Gemini CLI, Aider or a plain shell, each shown as
  *Needs you*, *Working* or *Idle*.
- **Reply from anywhere:** what you type is sent into that Terminal tab. Messages sent while an agent is
  busy wait in a queue.
- **Approve with a tap:** permission prompts and menus become buttons.
- **Get pinged when you're away:** push notifications to your phone (installable web app) or via ntfy.
- **Optional extras:** voice messages transcribed on your Mac (Whisper), file uploads, slash commands,
  shell chats with Tab completion, and remote access via Tailscale or Cloudflare.

It's one small Python server and one HTML page. It needs no account and no cloud service, and nothing
leaves your Mac unless you turn on remote access or push.

> **Status:** early, shared with a few testers. macOS + Terminal.app only for now.
> Feedback is very welcome: please open an issue.

## Requirements

- macOS with **Terminal.app** (iTerm2 and tmux aren't supported yet)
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
| **Your own agents in New chat** | none | `agents`: `[{"name": "...", "command": "..."}]` |
| **List idle shell tabs** | none | `show_idle_shells` |

`push_hours` is in local time: outside it, pushes wait (urgent P0 ones still go through).

### Flag "needs you at the Mac"

`bin/needs-mac "<what to do>"` marks the current agent session as blocked on something only you can do at
the computer. The phone shows a reminder, and it clears when you reply. Agents can call it from their
instructions.

## Where things are stored

| What | Where |
|---|---|
| Dashboard key (for other devices) | `~/.claude/dashboard-token` (created on first run, mode 600) |
| App state: pins, mutes, queue, push subscriptions | `~/.claude/dashboard-state.json` |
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
