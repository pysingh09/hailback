#!/usr/bin/env python3
"""Fail if anything personal or secret is about to be committed or published.

Checks every tracked file (or the files given) for:
  - secrets: private keys, GitHub/OpenAI/Anthropic/AWS/Slack tokens, JWTs, long hex keys
  - personal paths: /Users/<name>/ and /home/<name>/
  - email addresses (example.com and GitHub no-reply are fine)
  - public IP addresses (loopback, private ranges and documentation ranges are fine)
  - real Cloudflare Access team domains and Tailscale machine names
  - your own private words: names, domains, client names. They are NOT stored in this repo (that would
    publish them). Put one per line in ~/.config/hailback/private-terms, or in the PRIVATE_TERMS
    environment variable (a GitHub Actions secret in CI).

  python3 tools/check_private.py               # all tracked files
  python3 tools/check_private.py --staged      # what's about to be committed (used by the pre-commit hook)
  python3 tools/check_private.py --history     # every version of every file in git history

A line can opt out with the marker  privacy-ok  in a comment, for a value that's meant to be there.
"""
import ipaddress, os, re, subprocess, sys

ROOT = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True).stdout.strip() or "."
BINARY = (".png", ".jpg", ".jpeg", ".gif", ".ico", ".pdf", ".woff", ".woff2")

PATTERNS = [
    ("private key", r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    ("GitHub token", r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{30,}|\bgithub_pat_[A-Za-z0-9_]{40,}"),
    ("API key", r"\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{24,}"),
    ("AWS key", r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"),
    ("Slack token", r"\bxox[abprs]-[A-Za-z0-9-]{10,}"),
    ("JWT", r"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"),
    ("long hex secret", r"(?i)(?:secret|token|key|aud|password)[\"'\s:=]{1,6}[0-9a-f]{40,}"),
    ("home folder path", r"/(?:Users|home)/(?!you\b|me\b|runner\b|user\b|USER\b|<)[A-Za-z0-9._-]+"),
    ("Cloudflare Access team", r"(?<![a-z0-9-])(?!your-team\.|team\.)[a-z0-9-]+\.cloudflareaccess\.com"),
    ("Tailscale machine name", r"(?<![a-z0-9-])(?!your-mac\.|computer\.)[a-z0-9-]+\.(?!your-tailnet\.|tailnet\.)[a-z0-9-]+\.ts\.net"),
]
PATTERNS = [(n, re.compile(p)) for n, p in PATTERNS]
EMAIL = re.compile(r"\b[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}\b")
EMAIL_OK = re.compile(r"@(example\.(com|org|net)|users\.noreply\.github\.com)$|^git@github\.com$", re.I)
IPV4 = re.compile(r"(?<![\d.])(\d{1,3}(?:\.\d{1,3}){3})(?![\d.])")


def private_terms():
    raw = os.environ.get("PRIVATE_TERMS", "")
    f = os.path.expanduser(os.environ.get("PRIVATE_TERMS_FILE", "~/.config/hailback/private-terms"))
    if os.path.exists(f):
        raw += "\n" + open(f).read()
    terms = [t.strip() for t in raw.splitlines() if t.strip() and not t.strip().startswith("#")]
    return [(t, re.compile(r"(?<![A-Za-z0-9])" + re.escape(t) + r"(?![A-Za-z0-9])", re.I)) for t in terms]


def ip_is_fine(s):
    try:
        ip = ipaddress.ip_address(s)
    except ValueError:
        return True  # version numbers like 1.2.3.4000 etc.
    doc = any(ip in ipaddress.ip_network(n) for n in ("192.0.2.0/24", "198.51.100.0/24", "203.0.113.0/24"))
    return ip.is_private or ip.is_loopback or ip.is_unspecified or ip.is_link_local or doc


def scan_text(name, text, terms, hide_terms):
    found = []
    for n, line in enumerate(text.splitlines(), 1):
        if "privacy-ok" in line:
            continue
        for label, rx in PATTERNS:
            if rx.search(line):
                found.append((name, n, label, rx.search(line).group(0)))
        for m in EMAIL.finditer(line):
            if not EMAIL_OK.search(m.group(0)):
                found.append((name, n, "email address", m.group(0)))
        for m in IPV4.finditer(line):
            if not ip_is_fine(m.group(1)):
                found.append((name, n, "public IP address", m.group(1)))
        for t, rx in terms:
            if rx.search(line):
                found.append((name, n, "private term", "(hidden)" if hide_terms else t))
    return found


def git(*args):
    return subprocess.run(["git", "-C", ROOT, *args], capture_output=True, text=True, errors="replace").stdout


def main():
    args = sys.argv[1:]
    terms = private_terms()
    hide = bool(os.environ.get("CI"))  # never print the private words into public CI logs
    found = []
    if "--history" in args:
        seen = set()
        for blob_line in git("rev-list", "--all", "--objects").splitlines():
            parts = blob_line.split(" ", 1)
            if len(parts) != 2 or parts[1].lower().endswith(BINARY) or parts[0] in seen:
                continue
            if git("cat-file", "-t", parts[0]).strip() != "blob":
                continue
            seen.add(parts[0])
            found += scan_text(f"{parts[1]} (blob {parts[0][:8]})", git("cat-file", "-p", parts[0]), terms, hide)
        # commit messages and author emails too
        for line in git("log", "--all", "--format=%H %ae%n%B").splitlines():
            found += scan_text("commit message/author", line, terms, hide)
    else:
        files = [a for a in args if not a.startswith("--")]
        if "--staged" in args:
            files = [f for f in git("diff", "--cached", "--name-only", "--diff-filter=ACMR").splitlines()]
        elif not files:
            files = git("ls-files").splitlines()
        for f in files:
            if f.lower().endswith(BINARY):
                continue
            text = git("show", f":{f}") if "--staged" in args else open(os.path.join(ROOT, f), errors="replace").read()
            found += scan_text(f, text, terms, hide)
    if not terms:
        print("note: no private terms configured (~/.config/hailback/private-terms or PRIVATE_TERMS); "
              "only generic checks ran", file=sys.stderr)
    if found:
        print("Personal or secret data found. Remove it, or add  privacy-ok  to the line if it's meant to be there:\n")
        for name, n, label, what in found:
            print(f"  {name}:{n}: {label}: {what}")
        sys.exit(1)
    print(f"privacy check passed ({'history' if '--history' in args else 'files'}, {len(terms)} private terms)")


if __name__ == "__main__":
    main()
