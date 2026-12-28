#!/usr/bin/env python3
"""hb.py writes down every text it sends to another chat, before it goes out, and nothing it refused."""
import http.server, json, os, stat, subprocess, sys, tempfile, threading
HB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "hb.py")
CHATS = [{"session_id": "aaaaaaaa-1", "state": "done", "tty": "t1"}, {"session_id": "bbbbbbbb-2", "state": "working"},
         {"session_id": "cccccccc-3", "state": "approval"}, {"session_id": "dddddddd-4", "state": "done", "tty": "t9"}]
got = []


class Fake(http.server.BaseHTTPRequestHandler):
    def answer(self, x):
        b = json.dumps(x).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        self.answer({"sessions": CHATS})

    def do_POST(self):
        got.append((self.path, json.loads(self.rfile.read(int(self.headers["Content-Length"])))))
        self.answer({"ok": True, "tty": "t9"})

    def log_message(self, *a):
        pass


srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fake)
threading.Thread(target=srv.serve_forever, daemon=True).start()
with tempfile.TemporaryDirectory() as home:
    sent = os.path.join(home, ".config", "hailback", "sent.jsonl")

    def hb(*a):
        env = {**os.environ, "HOME": home, "USERPROFILE": home, "HAILBACK_URL": f"http://127.0.0.1:{srv.server_port}",
               "HAILBACK_MAIN": os.path.join(home, "none.json"), "CLAUDE_CODE_SESSION_ID": "me", "PYTHONUTF8": "1"}
        return subprocess.run([sys.executable, HB, *a], env=env, capture_output=True, text=True, encoding="utf-8", timeout=60)

    def rows():
        return [json.loads(x) for x in open(sent, encoding="utf-8")] if os.path.exists(sent) else []

    assert hb("chats").returncode == 0 and not rows(), "reading is not sending"
    assert "Sent." in hb("send", "aaaaaaaa", "Go", "on: नमस्ते").stdout
    assert [(r["to"], r["from"], r["text"]) for r in rows()] == [("aaaaaaaa-1", "me", "Go on: नमस्ते")], rows()
    assert got[-1] == ("/api/send", {"tty": "t1", "text": "Go on: नमस्ते"}), got
    assert "Sent." in hb("send", "bbbbbbbb", "later").stdout and got[-1][0] == "/api/queue" and rows()[-1]["text"] == "later"
    assert hb("new", home, "first words").returncode == 0 and got[-1][0] == "/api/new"
    assert (rows()[-1]["to"], rows()[-1]["text"]) == (os.path.realpath(home), "first words")
    n, g = len(rows()), len(got)
    assert hb("send", "cccccccc", "yes").returncode and hb("send", "aaaaaaaa", "/clear").returncode and hb("send", "nobody00", "x").returncode
    assert (len(rows()), len(got)) == (n, g), "a refused text is neither sent nor written down"
    if os.name != "nt":
        assert stat.S_IMODE(os.stat(sent).st_mode) == 0o600, "only the user may read it"
    os.remove(sent)
    os.mkdir(sent)
    r = hb("send", "aaaaaaaa", "Go")
    assert r.returncode and "Not sent" in r.stderr and len(got) == g, "what can't be written down isn't sent"
print("ok: sent messages are written down")
