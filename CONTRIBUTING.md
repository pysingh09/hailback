# Contributing

Thanks for trying Hailback and helping improve it. Bug reports, ideas and pull requests are all welcome.

## Reporting

- **Bugs and ideas:** open an issue. Include your macOS version, Python version (`python3 --version`), the
  agent you were using (Claude Code, Codex…) and what you expected.
- **Security problems:** please don't open a public issue. See [SECURITY.md](SECURITY.md).

## Working on the code

```bash
git clone git@github.com:pysingh09/hailback.git && cd hailback
git config core.hooksPath tools/hooks   # once: blocks commits with personal data (see below)
python3 server.py 7790 --test           # a second copy on another port; --test: no pushes, no queue typing
```

**If you use Hailback every day, develop in a separate clone.** Keep the copy your background service
runs as a plain clone you only `git pull`, so a half-finished change never takes down the dashboard you
rely on (or your phone's access to it). A second server on another port is enough to try changes.

Optional: deploy automatically after each push to `main` with
`git config hailback.deployCommand "<your deploy script>"` (used by `tools/hooks/reference-transaction`;
runs in the background, logs to `~/Library/Logs/hailback-deploy.log`, shows a notification).

The whole app is `server.py` (stdlib Python) plus `index.html` (one page, no build step). Agent-specific
code goes through the providers in `providers.py`. Never assume Claude Code outside its provider (see
[docs/ROADMAP.md](docs/ROADMAP.md)).

Before you open a pull request:

```bash
python3 tools/check_private.py   # personal data and secrets
python3 tools/check_web.py       # page JavaScript parses (needs node)
./tools/smoke_test.sh            # starts as a brand-new user and answers
```

GitHub Actions runs the same checks, plus a secret scan of the full history, on every push and pull request.

## Ground rules

1. **No personal values in code.** No names, emails, `/Users/…` paths, domains, IPs, tokens, or client
   or project names. Anything specific to one person's setup goes in their private config
   (`~/.config/hailback/config.json`) under a new config key, with a generic default in code.
2. **The core stays stdlib-only.** Optional features may use an extra package if they degrade gracefully
   without it, and its license must be MIT-compatible (MIT, BSD, Apache-2.0, ISC…).
3. **UI copy says "you".** Keep it short and plain.
4. **Commits are published.** Use your GitHub no-reply email (`git config user.email
   <id>+<login>@users.noreply.github.com`); the pre-commit hook enforces it.

### Private words

`tools/check_private.py` also blocks words you list in `~/.config/hailback/private-terms`, one per line (for
example your name, company, client names, domains). The list stays on your machine and is never committed.
In CI, the maintainers' list comes from the `PRIVATE_TERMS` Actions secret.

## License

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
