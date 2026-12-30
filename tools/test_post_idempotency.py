"""A POST sent twice with the same X-Hb-Req key (the app retrying on another address after a timeout)
is done once: the repeat gets the first answer instead of typing the message again.
Run: python tools/test_post_idempotency.py   (CI: Linux, macOS, Windows)"""
import http.client
import json
import os
import sys
import tempfile
import threading
import time
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
with tempfile.TemporaryDirectory() as directory:
    with patch.dict(os.environ, {"HOME": directory, "USERPROFILE": directory, "DASH_CONFIG": os.devnull, "HAILBACK_SENT": os.path.join(directory, "sent.jsonl")}):
        import server

calls = []
lock = threading.Lock()


def slow_send(tty, text):
    with lock:
        calls.append((tty, text))
    time.sleep(0.8)  # like _submit_check waiting for the text to leave the input box
    return "ok"


LOCAL = {"Host": "localhost:7788", "Origin": "http://localhost:7788", "X-Dash": "1", "Content-Type": "application/json"}

with tempfile.TemporaryDirectory() as directory, patch.object(server, "STATE_FILE", str(Path(directory) / "state.json")), \
        patch.object(server, "send_text", side_effect=slow_send):
    with server.ThreadingHTTPServer(("127.0.0.1", 0), server.H) as httpd:
        threading.Thread(target=httpd.serve_forever, daemon=True).start()

        def post(path, payload, key=None):
            conn = http.client.HTTPConnection("127.0.0.1", httpd.server_port, timeout=60)
            try:
                conn.request("POST", path, json.dumps(payload), {**LOCAL, **({"X-Hb-Req": key} if key else {})})
                r = conn.getresponse()
                return r.status, json.loads(r.read())
            finally:
                conn.close()

        try:
            msg = {"tty": "/dev/ttys990", "text": "hello"}
            # the same key twice, one after the other: typed once, the same answer both times
            a = post("/api/send", msg, "req-aaaaaaaa1")
            b = post("/api/send", msg, "req-aaaaaaaa1")
            assert len(calls) == 1, calls
            assert a == b and a[0] == 200 and a[1]["ok"], (a, b)
            print("same key, one after the other: sent once: ok")

            # different keys: two real sends
            post("/api/send", msg, "req-bbbbbbbb1")
            post("/api/send", msg, "req-bbbbbbbb2")
            assert len(calls) == 3, calls
            print("different keys: sent twice: ok")

            # the same key while the first is still running (the retry overlaps it): typed once
            del calls[:]
            out = []
            ts = [threading.Thread(target=lambda: out.append(post("/api/send", msg, "req-cccccccc1"))) for _ in range(3)]
            for t in ts:
                t.start()
                time.sleep(0.1)
            for t in ts:
                t.join(30)
            assert len(calls) == 1, calls
            assert len(out) == 3 and all(o == out[0] for o in out) and out[0][1]["ok"], out
            print("same key at the same time: sent once: ok")

            # no key (older pages, scripts): every POST is done, as before
            del calls[:]
            post("/api/send", msg)
            post("/api/send", msg)
            assert len(calls) == 2, calls
            print("no key: unchanged: ok")

            # a malformed key is ignored rather than trusted
            del calls[:]
            post("/api/send", msg, "x")
            post("/api/send", msg, "x")
            assert len(calls) == 2, calls
            print("bad key ignored: ok")

            # keys are forgotten after a while, and the store stays small
            server._req_seen.clear()
            for i in range(server.REQ_KEEP_MAX + 50):
                server._req_claim(f"req-fill-{i:06d}")
            assert len(server._req_seen) <= server.REQ_KEEP_MAX, len(server._req_seen)
            server._req_seen.clear()
            with patch.object(server.time, "time", return_value=time.time() - server.REQ_KEEP_S - 5):
                server._req_claim("req-old-000001")[0]["done"].set()
            assert server._req_claim("req-old-000001")[1] is True  # expired: done again
            print("keys expire and are bounded: ok")
        finally:
            httpd.shutdown()
print("ALL OK")
