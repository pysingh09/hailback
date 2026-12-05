#!/usr/bin/env python3
"""Syntax-check the page's JavaScript (inline <script> blocks in HTML pages, plus sw.js) with node --check."""
import os, re, subprocess, sys, tempfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
files = [os.path.join(root, "sw.js")]
tmp = tempfile.mkdtemp()
for page in ("index.html", "pair.html"):
    html = open(os.path.join(root, page)).read()
    blocks = re.finditer(r"<script(?![^>]*\bsrc=)[^>]*>(.*?)</script>", html, re.S)
    for i, block in enumerate(blocks):
        suffix = "mjs" if 'type="module"' in block.group(0) else "js"
        p = os.path.join(tmp, f"{page}-script-{i}.{suffix}")
        open(p, "w").write(block.group(1))
        files.append(p)
bad = 0
for f in files:
    r = subprocess.run(["node", "--check", f], capture_output=True, text=True)
    if r.returncode:
        bad += 1
        print(r.stderr.replace(tmp + "/", ""), file=sys.stderr)
print(f"checked {len(files)} scripts, {bad} with errors")
sys.exit(1 if bad else 0)
