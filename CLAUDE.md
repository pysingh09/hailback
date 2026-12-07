# CLAUDE.md

Project guidelines (structure, style, tests, commits) are in [AGENTS.md](AGENTS.md). Read it first.

## Verify
- Run a test copy: `python3 server.py 7790 --test` (http://127.0.0.1:7790). It has push notifications and the message queue off; the main copy (port 7788) does both.
- Checks: the commands in `.github/workflows/checks.yml` (`tools/test_*.py`, `tools/check_web.py`, `tools/smoke_test.sh`, `tools/check_private.py`).
- API: `GET /api/sessions`, `/api/conversation?sid=`, `/api/screen?sid=`. Every POST needs `X-Dash: 1` and a same-origin `Origin` header, or it gets 403. The app also sends `X-Hb-Req: req-<random>` with each POST; a repeat with the same key is not done again.
- Terminal view (Chat | Terminal switch): only for chats started with New chat in tmux (`hb-` sessions). Endpoints `/api/term/stream`, `/api/term/input`, `/api/term/resize`, `/api/term/wheel`; details in [docs/TERMINAL.md](docs/TERMINAL.md).
- Test chat: `POST /api/new {"path": <scratch folder>, "agent": "shell" or "claude-code"}` on the test copy, never someone's real tabs (replies and key presses type into the tab). End it afterwards: ending closes its tmux session and the Terminal tab New chat opened.
- Browser: no login needed on this computer; check desktop (1400×900) and phone (390×844) widths.
- QA: run every check in [qa/regression.md](qa/regression.md) and add one line there per bug found.
- This repo is public: keep personal paths, hosts and names out of tracked files.
