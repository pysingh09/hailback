# QA regression checks

Run every check on each QA pass, in a real browser against a test copy (`python3 server.py 7790 --test`)
plus a throwaway agent chat (for example `tmux new -s hbqa`, then `claude` in a scratch folder).
The test copy has push and the message queue off; test those against the main copy.
POSTs need the header `X-Dash: 1` (and a same-origin `Origin`), as the app sends.

## Core checks

1. All automated checks pass (see `.github/workflows/checks.yml`): `check_private.py`, `compileall`, ruff, `test_*.py`, `check_web.py`, `smoke_test.sh`.
2. `/api/sessions` lists the same chats as the real Terminal tabs and tmux sessions.
3. A Claude Code menu (folder trust, permission prompt) shows as state `approval` with the right options; choosing one (`/api/screen-choose`, `/api/key`) answers it in the tab.
4. A reply (`/api/send`) reaches the right tab; the state goes Working → Needs approval → Idle (`done`).
5. Approving a Bash permission runs the command (check its side effect, e.g. a file written).
6. A message queued while the agent works is delivered and answered.
7. The conversation view shows the prompt, each tool step with command/output, and the reply; `/api/screen` returns the live pane.
8. Desktop (1400×900) and phone (390×844) layouts render with no console errors.

## Bugs found by QA (re-test each one)

- 2026-12-07: a message typed into a busy Claude Code chat (queued from Hailback, or typed mid-turn in the terminal) is missing from the conversation view. Claude Code stores it as an `attachment` of type `queued_command`, which the transcript reader ignored. Fixed 2026-12-07 (automated: `tools/test_queued_prompt.py`). Re-test live: queue a message while Claude Code runs a tool, then check a "You" bubble with that text appears.
