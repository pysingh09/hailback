"""A GET that hits a bad parameter or an error answers with a JSON error, instead of dropping the connection
(which the apps show as "can't connect").
Run: python tools/test_get_errors.py   (a throwaway HOME, a local test server on a free port)"""
import http.client
import json
import os
import sys
import tempfile
import threading
from pathlib import Path

HOME = tempfile.mkdtemp(prefix="hb-get-test-")
os.environ.update(HOME=HOME, USERPROFILE=HOME, DASH_CONFIG=os.devnull)
sys.argv = ["server.py", "7799", "--test"]
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import server  # noqa: E402

server.STATE_FILE = os.path.join(HOME, "state.json")
SID = "12345678-1234-1234-1234-123456789abc"
CHAT = {"session_id": SID, "agent": "claude-code", "tty": "", "state": "done"}
server._session_of = lambda sid, max_age=1.0: CHAT if sid == SID else None
server.conversation = lambda sid, limit=80: [{"role": "you", "text": f"limit {limit}"}]

with server.ThreadingHTTPServer(("127.0.0.1", 0), server.H) as httpd:
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    def get(path):
        conn = http.client.HTTPConnection("127.0.0.1", httpd.server_port, timeout=10)
        try:
            conn.request("GET", path, headers={"Host": "localhost:7799"})
            r = conn.getresponse()
            return r.status, json.loads(r.read() or b"null")
        finally:
            conn.close()

    code, body = get(f"/api/conversation?sid={SID}&limit=25")
    assert code == 200 and body["turns"][0]["text"] == "limit 25", (code, body)
    code, body = get(f"/api/conversation?sid={SID}&limit=abc")
    assert code == 400 and "number" in body["error"], (code, body)
    print("a bad limit is a 400 with a message: ok")

    def broken(max_age=1.0):
        raise RuntimeError("ps failed")

    server.sessions = broken
    code, body = get("/api/sessions")
    assert code == 500 and body["ok"] is False and "RuntimeError" in body["error"], (code, body)
    print("an error while listing sessions is a 500 with a message: ok")
    httpd.shutdown()

print("all GET error checks passed")
