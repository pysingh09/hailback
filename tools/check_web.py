#!/usr/bin/env python3
"""Syntax-check the page's JavaScript (inline <script> blocks in index.html, plus sw.js) with node --check."""
import os, re, subprocess, sys, tempfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
html = open(os.path.join(root, "index.html")).read()
blocks = [m.group(1) for m in re.finditer(r"<script(?![^>]*\bsrc=)[^>]*>(.*?)</script>", html, re.S)]
files = [os.path.join(root, "sw.js")]
tmp = tempfile.mkdtemp()
for i, b in enumerate(blocks):
    p = os.path.join(tmp, f"index-script-{i}.mjs" if 'type="module"' in b else f"index-script-{i}.js")
    open(p, "w").write(b)
    files.append(p)
bad = 0
for f in files:
    r = subprocess.run(["node", "--check", f], capture_output=True, text=True)
    if r.returncode:
        bad += 1
        print(r.stderr.replace(tmp + "/", "index.html → "), file=sys.stderr)
print(f"checked {len(files)} scripts, {bad} with errors")
sys.exit(1 if bad else 0)
