# Repository Guidelines

## Project Structure

Hailback is a terminal and coding-agent dashboard. `server.py` is the Python entry point, and `providers.py` handles agent-specific discovery and session data. Keep agent-specific behavior in the relevant provider and shared behavior compatible with ordinary shell sessions. `index.html` contains the browser UI, `sw.js` handles offline caching and push notifications, and `manifest.webmanifest` and `icons/` contain installable app assets. Tests and maintenance scripts live in `tools/`, operational guides in `docs/`, and service installers in `launchd/` and `windows/`.

## Local Development and Checks

- Run `python3 server.py 7790` and open `http://127.0.0.1:7790`. The frontend runs directly from source. If you run Hailback daily, develop in a separate clone.
- Run `python3 tools/check_web.py` with Node installed to syntax-check inline JavaScript and the service worker.
- Run `./tools/smoke_test.sh` to check startup and responses with a fresh user environment.
- Run `python3 tools/check_private.py` before submitting. Enable the repository hooks with `git config core.hooksPath tools/hooks`.

## Coding Style and Configuration

Use four-space indentation and `snake_case` for Python, and follow the surrounding JavaScript style. CI runs selected Ruff checks for syntax and common Python errors. Keep the core standard-library-only and compatible with Python 3.9. Optional packages must be MIT-compatible, with graceful fallback. Keep UI copy short and address the reader as “you.” Put machine-specific settings in `~/.config/hailback/config.json` and use generic defaults in tracked files.

## Testing

Run checks directly with Python, for example `python3 tools/test_folders.py`. Follow the `tools/test_<behavior>.py` pattern for standalone checks. The Windows CI job also runs `tools/ci_windows_backend_test.py` and related console checks. See `.github/workflows/checks.yml` for the full suite.

## Commits and Pull Requests

Recent commits use descriptive, behavior-focused subjects, often with issue or PR references. Use a GitHub no-reply commit email. Follow the PR template by summarizing the change, linking an issue when applicable, and describing what you tested, including the platform or agent when relevant.
