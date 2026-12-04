#!/usr/bin/env python3
"""Record the README demo (docs/screenshots/demo.gif) from made-up data, like tools/screenshots.py.

Story: a chat needs approval → you tap Yes → the test run shows live with its output → the agent finishes.

  CHROMIUM=/path/to/chrome python3 tools/demo_gif.py
"""
import copy, json, os, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import screenshots as d  # noqa: E402  (fixtures and the request handler)

OUT = os.path.join(d.OUT, "demo.gif")
SID = d.SESSIONS[0]["session_id"]
BASE = copy.deepcopy(d.CONVERSATIONS[SID])
TEST_CMD = "pnpm test --filter checkout"


def step(out=None, done=False):
    det = {"name": "Bash", "done": done, "error": False, "cmd": TEST_CMD}
    if out:
        det["out"] = out
    return {"role": "tool", "text": "Bash: " + TEST_CMD, "ts": d.iso(5), "detail": det}


SCENES = [  # (seconds on screen, session changes, conversation)
    (2.2, {}, BASE),
    (1.0, {"_press": True}, BASE),
    (1.6, {"state": "working", "raw_status": "busy", "pending_tool": None, "last_tool": "Bash " + TEST_CMD}, BASE + [step()]),
    (1.6, {"state": "working", "raw_status": "busy", "pending_tool": None, "last_tool": "Bash " + TEST_CMD},
     BASE + [step(" RUN  checkout/total.test.ts\n ✓ coupon + tax (3 ms)\n ✓ free shipping threshold (1 ms)")]),
    (2.2, {"state": "working", "raw_status": "busy", "pending_tool": None, "last_tool": "Bash " + TEST_CMD},
     BASE + [step(" ✓ checkout/total.test.ts (3)\n ✓ checkout/cart.test.ts (6)\n ✓ checkout/shipping.test.ts (5)\n\n Tests  14 passed (14)\n Duration  1.21s", done=True)]),
    (3.2, {"state": "done", "raw_status": "idle", "pending_tool": None, "last_tool": "",
           "last_reply": "All 14 checkout tests pass. The rounding fix is ready to commit."},
     BASE + [step(" ✓ checkout/total.test.ts (3)\n ✓ checkout/cart.test.ts (6)\n ✓ checkout/shipping.test.ts (5)\n\n Tests  14 passed (14)\n Duration  1.21s", done=True),
             {"role": "claude", "text": "All **14 checkout tests pass**. The rounding fix is ready to commit — want me to open a pull request?", "ts": d.iso(1)}]),
]


def main():
    from playwright.sync_api import sync_playwright
    from PIL import Image
    live = {"conv": BASE}
    orig_api = d.api

    def api(path, query):
        if path == "/api/conversation" and SID in (query or ""):
            return {"turns": live["conv"]}
        return orig_api(path, query)

    d.api = api
    frames, durations = [], []
    tmp = os.path.join(d.OUT, ".frame.png")
    with sync_playwright() as p:
        b = p.chromium.launch(executable_path=os.environ.get("CHROMIUM") or None)
        c = b.new_context(viewport={"width": 1280, "height": 760}, device_scale_factor=1, color_scheme="dark", service_workers="block")
        c.add_init_script("localStorage.setItem('theme','dark');localStorage.setItem('steps','full')")

        def handle(route):
            url = route.request.url[len(d.ORIGIN):] or "/"
            path, _, query = url.partition("?")
            if path.startswith("/api/"):
                return route.fulfill(status=200, content_type="application/json", body=json.dumps(api(path, query)))
            f = os.path.join(d.ROOT, "index.html" if path == "/" else path.lstrip("/"))
            if not os.path.isfile(f):
                return route.fulfill(status=404, body="")
            route.fulfill(status=200, content_type="text/html" if f.endswith(".html") else "application/octet-stream", body=open(f, "rb").read())

        c.route(f"{d.ORIGIN}/**", handle)
        m = c.new_page()
        m.goto(d.ORIGIN + "/#s=" + SID)
        m.wait_for_timeout(1500)
        original = copy.deepcopy(d.SESSIONS[0])
        for secs, change, conv in SCENES:
            if change.get("_press"):
                m.evaluate("""() => { const y = [...document.querySelectorAll('#r-appr button, .appr button')].find(b => b.textContent.trim() === 'Yes');
                                      if (y) { y.style.outline = '3px solid #fff'; y.style.transform = 'scale(0.94)'; } }""")
            else:
                d.SESSIONS[0].clear(); d.SESSIONS[0].update(original); d.SESSIONS[0].update(change)
                if change:  # the page reloads a thread when its activity time moves
                    d.SESSIONS[0].update(last_activity=time.time(), tab_title="Storefront · Checkout tests")
                live["conv"] = conv
                m.evaluate("() => { tick(); }")
                m.wait_for_timeout(900)
                m.evaluate("""() => { const s = [...document.querySelectorAll('details.step')].pop(); if (s) s.open = true;
                                      const th = document.querySelector('#thread'); th.scrollTop = th.scrollHeight; }""")
                m.wait_for_timeout(250)
            m.screenshot(path=tmp)
            frames.append(Image.open(tmp).convert("RGB").resize((960, 570), Image.LANCZOS))
            durations.append(int(secs * 1000))
        b.close()
    os.remove(tmp)
    pal = [f.quantize(colors=128, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE) for f in frames]
    pal[0].save(OUT, save_all=True, append_images=pal[1:], duration=durations, loop=0, optimize=True)
    print(f"wrote {OUT} ({os.path.getsize(OUT) // 1024} KB, {len(frames)} frames)")


if __name__ == "__main__":
    main()
