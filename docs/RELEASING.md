# Going public and releasing

## One-time: before the repository goes public

Automated (must be green on `main`):

- [ ] **checks** workflow passes. It covers:
  - personal-data scan of the files and the full history (with the `PRIVATE_TERMS` secret set)
  - gitleaks secret scan
  - Python 3.10 and 3.13, plus the python3 that ships with macOS
  - page JavaScript
  - license and hygiene checks
  - the macOS start-up test
- [ ] `python3 tools/check_private.py --history` passes locally too, with your full private-terms list

By hand:

- [ ] Look through the screenshots in `docs/screenshots/` once more: demo data only
- [ ] Check every commit author is a no-reply address: `git log --format='%ae' | sort -u`
- [ ] Trademark check of the name "Hailback" (e.g. USPTO / EUIPO / WIPO search)
- [ ] README quick start works on a second Mac (a friend's) from a fresh clone

Then flip it: Settings → General → Danger zone → Change visibility → Public. Right after:

- [ ] Settings → Code security: turn on **Secret scanning** + **Push protection**, **Dependabot alerts**,
      and **Private vulnerability reporting** (some are only free once the repo is public)
- [ ] Settings → Branches: protect `main`: require a pull request and the **checks** workflow, and block force pushes
- [ ] Add topics: `claude-code`, `codex`, `ai-agents`, `terminal`, `macos`, `pwa`, `self-hosted`
- [ ] Settings → General: set the social preview image (`docs/screenshots/hero.png`)

## Each release

1. Update the version notes (what changed, anything users must do).
2. Bump `SHELL` in `sw.js` if the page changed, so installed apps update.
3. Tag and publish: `git tag v0.x.y && git push --tags`, then `gh release create v0.x.y --generate-notes`.

Versioning: `0.x` while it's early; breaking config changes bump the minor number and are called out in the notes.
