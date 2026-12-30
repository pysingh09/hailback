# Repository Guidelines

## Project Structure

Hailback is a terminal and coding-agent dashboard. `server.py` is the Python entry point, and `providers.py` handles agent-specific discovery and session data. Keep agent-specific behavior in the relevant provider and shared behavior compatible with ordinary shell sessions. `voicectl.py` turns a spoken command into one checked action (voice control; the Mac app's side is `VoiceControl.swift`). `sentonce.py` remembers which requests were delivered, so a retry never sends twice (the app's side is `Delivery.swift`). After changing the routing words in `voicectl.py`, run `python3 tools/check_routes.py 2` (real model, needs a Claude login; not in CI). `tmuxctl.py` drives tmux panes (also the Terminal view's mirror), `index.html` contains the browser UI (the Terminal view uses the vendored, unmodified xterm.js in `vendor/xterm/`, which the secret scan skips via `.gitleaks.toml`), `sw.js` handles offline caching and push notifications, and `manifest.webmanifest` and `icons/` contain installable app assets. Tests and maintenance scripts live in `tools/`, operational guides in `docs/` (design specs and plans in `docs/superpowers/`), QA checks in `qa/regression.md`, service installers in `launchd/` and `windows/`, the native Mac app (SwiftUI + SwiftTerm, no webview) in `macos/` (`macos/build-app.sh`), and the iPhone app in `ios/` (`ios/build-app.sh`, xcodegen; shares `API.swift`, `QueryFilter.swift` and `ApprovalBar.swift` with the Mac app).

## Local Development and Checks

- Run `python3 server.py 7790` and open `http://127.0.0.1:7790`. The frontend runs directly from source. If you run Hailback daily, develop in a separate clone.
- Run `python3 tools/check_web.py` with Node installed to syntax-check inline JavaScript and the service worker.
- Run `./tools/smoke_test.sh` to check startup and responses with a fresh user environment.
- Run `python3 tools/check_private.py` before submitting, and `python3 tools/check_private.py --history` before pushing: CI rejects any email address in commit messages, so leave out trailers such as `Co-Authored-By: … <email>`. Enable the repository hooks with `git config core.hooksPath tools/hooks`.

## Coding Style and Configuration

Use four-space indentation and `snake_case` for Python, and follow the surrounding JavaScript style. CI runs selected Ruff checks for syntax and common Python errors. Keep the core standard-library-only and compatible with Python 3.9. Optional packages must be MIT-compatible, with graceful fallback. Keep UI copy short and address the reader as “you.” Put machine-specific settings in `~/.config/hailback/config.json` and use generic defaults in tracked files.

## Testing

Run checks directly with Python, for example `python3 tools/test_folders.py`. Follow the `tools/test_<behavior>.py` pattern for standalone checks. Tests that need tmux (`test_tmux.py`, `test_term_mirror.py`, `test_term_history.py`) use a private tmux server and skip when tmux is missing. Every POST from the app carries an `X-Hb-Req` key so a retried request runs once (`test_post_idempotency.py`); keep that when adding POST routes. The Windows CI job also runs `tools/ci_windows_backend_test.py` and related console checks. See `.github/workflows/checks.yml` for the full suite.

## Commits and Pull Requests

Recent commits use descriptive, behavior-focused subjects, often with issue or PR references. Use a GitHub no-reply commit email. Follow the PR template by summarizing the change, linking an issue when applicable, and describing what you tested, including the platform or agent when relevant.

## Branches and installs

`main` is the only source of what people run.
- Finish work by merging it: pull request, green checks, squash-merge, then delete the branch (local and on GitHub) and its worktree. Don't start a second long-lived branch on top of an unmerged one.
- Don't leave changes uncommitted in the `main` folder. Start a branch before the first edit.
- Install only from an up-to-date `main`: `macos/build-app.sh --install` refuses anything else, and refuses to replace an app that has unmerged work. `--install --unmerged` is for trying a branch before you merge it. The same goes for a server you run daily: update it from `origin/main`.
