# Hailback: open-source roadmap

Goal: publish this as an open-source, **local-first** tool. It shows every **terminal agent session**
running on your machine: Claude Code today, then Codex, Gemini CLI, Aider, or any program in a terminal tab. It and lets you read, reply, approve, dictate and manage them from a desktop browser or, if you
want, an installable phone app from anywhere.

Guiding rule: **the core works alone, and everything else is an optional module you switch on in config.**
Someone who only wants a desktop dashboard installs nothing extra. Someone who wants phone access, push and
voice adds those modules.

## 1. Module map

| Module | What it does | Options (config) | Needs | Default |
|---|---|---|---|---|
| **core** | Finds sessions (`~/.claude/sessions`, transcripts) and works out their state (working / needs you / needs approval / idle). Provides the REST API and the web UI (chats, board, reader, session info) | none | Python 3.10+ stdlib only | on |
| **terminal adapter** | Talks to the terminal app: list tabs, type text, press a menu key, focus, open, close | `terminal: macos-terminal` (today) · `iterm2` · `tmux` · `none` (read-only) | the terminal app | auto-detect |
| **access** | How the UI is reached | `local` (127.0.0.1) · `lan` (key cookie) · `cloudflare` (Tunnel + Access JWT) · `tailscale` (serve + identity headers) | depends on mode | `local` |
| **notifications** | Tells you when a chat needs you while you're away | providers `webpush` · `ntfy` · `none`, plus rules (away time, quiet hours, mute) | webpush: HTTPS + `cryptography` | `none` |
| **voice** | Voice note → text in the reply box | `local-whisper` (whisper.cpp server) · `openai-compatible` endpoint · `none` | whisper.cpp + model | `none` |
| **uploads** | Attach files and photos, saved locally and referenced by path | on / off, size limit, folder | none | on |
| **hooks** | Run your own command on events (needs you, finished, phone in use). This replaces anything owner-specific, like our `sound.sh` integration | `hooks: { "<event>": "<command>" }` | none | none |
| **PWA shell** | Install to the home screen, offline copy, app badge | automatic when served over HTTPS | HTTPS | auto |

Each module **reports whether it's enabled** in `/api/capabilities`, and the UI hides what's off: no mic
without voice, no notification settings without a provider, no "Open tab" without a terminal adapter.

## 1b. Agent providers (agent-agnostic by design)

It's a terminal: what runs in a tab is up to the user. The dashboard never assumes Claude Code. An
**agent provider** recognises what's running in a tab (process name and command line) and adds what it
knows. Every tab gets at least the generic level.

| Level | What works | Providers |
|---|---|---|
| **0 · Any terminal tab** | Tab list, title, folder, running program, busy or idle (terminal or CPU), **last screen of text** (Terminal `history` / tmux `capture-pane`), type a message and press Enter, keys (1–9, Esc, Ctrl-C), close the tab, start a command in a new tab | `generic`: shells, builds, dev servers, any CLI |
| **1 · Agent with a transcript** | Adds the conversation reader with your messages and the agent's replies, last-reply preview, unread counts, search, context use (when recorded) | `codex` (`~/.codex/sessions/**/rollout-*.jsonl`: cwd, session ID, context window, turn events), `gemini` (`~/.gemini/`, to be mapped), `aider` (`.aider.chat.history.md`) |
| **2 · Agent with live status** | Adds exact working / idle / needs-approval states, permission and question menus as buttons, compact and clear actions | `claude-code` (`~/.claude/sessions/<pid>.json` status, transcripts, AskUserQuestion), and more as other CLIs expose status |

Provider interface (small and testable):
`match(proc) → bool` · `status(tab)` · `conversation(tab, limit)` · `pending_menu(tab)` · `context(tab)` ·
`actions` (e.g. compact → `/compact` for Claude, its equivalent for others) · `launch_command` (for New chat).

UI rules:
- A chat shows the agent's name or logo badge (Claude, Codex, Gemini, Shell…).
- The app offers only what the provider supports: no "Compact" for a shell, and plain screen text when there's no transcript.
- **New chat** asks which agent to start, from a configurable list:
  `"agents": [{"name":"Claude Code","command":"claude"},{"name":"Codex","command":"codex"},{"name":"Gemini","command":"gemini"},{"name":"Shell","command":""}]`.
  Users add their own (e.g. `headroom wrap claude`, `aider --model …`).

Mapping a tab to a session: Claude Code links by pid (its status file). For the others, match the
transcript whose `cwd` and start time fit the process in that tab. Fall back to level 0 if unsure.

## 2. Target code layout

```
hailback/
├── hailback/
│   ├── core/          tabs.py (discovery), state.py, api.py
│   ├── providers/     base.py (interface + level 0 generic) · claude_code.py · codex.py · gemini.py · aider.py
│   ├── terminal/      base.py (interface) · macos_terminal.py · iterm2.py · tmux.py
│   ├── access/        local.py · lan.py · cloudflare.py (JWT verify) · tailscale.py
│   ├── notify/        base.py (rules) · webpush.py · ntfy.py
│   ├── voice/         base.py · whisper_local.py · openai_compat.py
│   ├── hooks.py       config.py (schema, defaults, validation)
│   └── web/           index.html (split later into app.js / app.css) · sw.js · manifest · icons
├── templates/         launchd/*.plist.tmpl · systemd/*.service.tmpl · cloudflared.yml.tmpl
├── config.example.json
├── docs/              README sections per module, ROADMAP.md, SECURITY.md
└── tests/             transcript parsing, state rules, choices parser, webpush round-trip, auth
```

Interfaces are small, for example `TerminalAdapter`: `tabs()`, `type_text(tab, text)`, `press_key(tab, key)`,
`focus(tab)`, `open(cwd, command)`, `close(tab)`. The macOS Terminal code we have today becomes the first
adapter, without changing its behaviour.

## 3. Config (one private file, generic defaults in code)

`~/.config/hailback/config.json`, mode 0600, never in the repo. `config.example.json` documents it:

```json
{
  "port": 7788,
  "terminal": "auto",
  "access": { "mode": "local" },
  "notifications": { "providers": [], "away_seconds": 120, "quiet_hours": "23:00-08:00", "timezone": "local" },
  "voice": { "provider": "none", "url": "http://127.0.0.1:8178/inference", "vocabulary": [] },
  "uploads": { "enabled": true, "max_mb": 25, "dir": "~/.claude/dashboard-uploads" },
  "hooks": {}
}
```

Cloudflare mode adds `access.team_domain` and `access.aud`. ntfy adds `notifications.ntfy.topic`. Secrets
(tokens, VAPID key, dashboard key) stay in their own 0600 files and are referenced by path.

## 4. Phases

**Done so far (2026-12-04):** level-0 provider (any tab, including plain shells), Codex level-1 provider, agent picker in New chat, Stop (Esc / Ctrl‑C).

**Phase 0 (now, ongoing):** keep shipping features, but config-driven. No personal values in code, and every
new feature sits behind a config switch. *(Started 2026-12-03: Access team, voice vocabulary and Whisper URL
already come from config.)*

**Phase 1: modularise without changing behaviour.**
- Split `server.py` into the package above, and add `/api/capabilities` so the UI hides disabled features.
- Move owner-specific behaviour into **hooks**, configured privately: the phone-in-use marker for `sound.sh`, the ntfy topic file.
- UI copy: "you", never a name.

**Phase 2: make it installable by a stranger.**
- `hailback setup`: an interactive wizard that writes the config, sets up the chosen modules and installs launchd or systemd units from templates.
- README with a 2-minute local quick start, then one optional section per module.
- `SECURITY.md`: threat model. Typing into terminals means remote access must always be authenticated, and the server binds to localhost unless a mode says otherwise.
- Tests for the parsers and auth, plus CI.

**Phase 3: publish.**
- Fresh public repo, history-clean export, no personal commits, MIT licence (recommended).
- Screenshots, CHANGELOG, first release.

**Phase 4: reach.**
- `tmux` adapter (Linux, servers, SSH), then iTerm2.
- Tailscale access mode; a Docker-free Linux install.

## 5. Rules for every change (also in mac-setup/CLAUDE.md)

1. No personal names, emails, paths, domains, IDs or client names in code; use config.
2. A new feature is a module or behind a switch, and is reported in capabilities.
3. Local-first: no telemetry, no third-party calls unless a module the user enabled needs them.
4. Remote access is never unauthenticated; the server binds to 127.0.0.1 by default.
5. Commits: no co-author attribution.

## 6. Decisions (2026-12-04, delegated by the owner)

**Who it's for:** developers who run **several Claude Code sessions in parallel** (agentic, multi-project work: freelancers, agencies, team leads) and step away from the desk, but don't want agents sitting blocked on a question or a permission prompt. The trend this serves: parallel, longer-running agents, and checking in from a phone.

| Decision | Choice | Why |
|---|---|---|
| **Name** | **Hailback** (repo `hailback`) | Agents hail you, you answer back. Not tied to the "Claude" trademark, and agent-agnostic. Chosen 2026-12-04: no GitHub repos or users, PyPI/npm/Homebrew free, hailback.com parked for sale, .sh/.io unregistered. `agentpager` was dropped (two similar GitHub projects). **Run a trademark search before the public launch.** Tagline: "Answer your terminal AI agents from anywhere." |
| **Licence** | MIT | Widest adoption; standard for developer tools. |
| **Agent support** | **Agent-agnostic**: providers with levels (any tab → transcript agents → live-status agents). Claude Code first (done), then **Codex**, then Gemini CLI and Aider | It's a terminal; users choose what runs in it. Codex already writes rich session files, so it's the cheapest big win. |
| **Next terminal adapter** | **tmux**, then iTerm2 | tmux covers Linux, remote servers and SSH, where many Claude Code power users work, and its `send-keys` is more reliable than AppleScript. iTerm2 is the popular Mac choice after that. |
| **Default access mode for newcomers** | `local`, then `tailscale` | Zero setup to start; Tailscale is the easiest secure "from anywhere" path for individuals. Cloudflare stays for people with a domain (it's what we use). |
| **UI** | Stay framework-free, split into ES modules | No build step, fast to load, easy for contributors to read. |
| **Runtime** | Python stdlib core; extras optional (`cryptography` for web push) | One less thing to install; modules pull in only what they need. |

**Adoption priorities**, in order: one-command install in local mode, the generic level-0 provider plus Codex, the tmux adapter, Linux support, Tailscale access, then push and voice.

## 7. Performance rules (apply to every change)

- **Never recompute per request what can be shared:** `sessions()` is cached for 1 s across all clients and the watcher, and invalidated after any POST.
- **Cache derived data on the source file's (mtime, size):** transcript scans, conversation views, session info.
- **HTTP done right:** ETag on JSON and HTML (a poll that changed nothing gets a bodyless 304; measured about 300 B instead of 13.6 KB); gzip text over 1 KB (page 124 KB → 35 KB); long-lived cache for icons and manifest; `no-cache` (revalidate) for the page and service worker.
- **Clients poll politely:** 2 s while visible, paused while hidden, exponential backoff (up to 30 s) while the server is unreachable. Next step: server-sent events instead of polling.
- **Keep heavy work off the request path:** Whisper runs as a warm background service; slow terminal calls are cached (tab list for 3 s).
- **Measure before and after** any performance change, and note the numbers in the commit message.

## 8. Platform compatibility (checked 2026-12-04)

**Today it runs on macOS with Terminal.app only.** It was built and tested there; nothing has been tried on Linux or Windows, and the server would not start on either (it calls `scutil` at import).

| Piece | macOS | Linux | Windows |
|---|---|---|---|
| Web UI / PWA (any browser, phone) | ✅ | ✅ (browser side is portable) | ✅ |
| Server core (stdlib HTTP, caching, auth, push, uploads) | ✅ | ✅ once the macOS calls below are behind adapters | ⚠️ mostly; paths and `os.killpg` need care |
| Finding Claude Code sessions (`~/.claude/sessions`, transcripts) | ✅ | ✅ same files | ✅ same files under `%USERPROFILE%` |
| Tab list, type text, press keys, open/close tabs | ✅ Terminal.app via AppleScript (13 `osascript` calls) | ❌ needs the **tmux adapter** (`list-panes`, `send-keys`, `new-window`, `capture-pane`) | ❌ needs a Windows Terminal/ConPTY adapter, or tmux inside WSL |
| Stop (Esc) | ✅ System Events key code (needs Accessibility) | tmux `send-keys Escape` | WSL + tmux |
| New tab "like the system" | ✅ Cmd-T via System Events, falls back to a new window when locked | tmux `new-window` (follows tmux's default-path) | `wt.exe new-tab` (follows Windows Terminal's profile settings) |
| Away detection (idle time) | ✅ `ioreg` HIDIdleTime | `xprintidle` / logind `IdleHint`; headless servers: last dashboard activity | `GetLastInputInfo` |
| Process info (`ps`, `lsof`) | ✅ | ✅ (`/proc` is simpler) | ❌ needs `psutil` or WMI |
| Auto-start | ✅ launchd | systemd user units | Task Scheduler / a service |
| Voice (whisper.cpp), Cloudflare tunnel | ✅ | ✅ | ✅ |
| Mac-only sounds hook (`sound.sh`, phone-quiet marker) | owner hook | via hooks module | via hooks module |

**Plan:** (1) move every `osascript`/`ioreg`/`scutil` call behind the `terminal` and `system` adapters (Phase 1), so the server starts anywhere and degrades to read-only when no adapter fits; (2) tmux adapter = Linux, servers, SSH and WSL in one go (Phase 4 moves up to right after Phase 1); (3) native Windows Terminal adapter last, since WSL + tmux already covers most Windows users of Claude Code. Add CI on macOS + Ubuntu for the parsers and the server start-up.

## 9. Still open

- When to publish (the owner decides).
- Whether to keep this repo's history private and export a clean copy (recommended) or start the public repo fresh.
