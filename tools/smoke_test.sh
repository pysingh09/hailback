#!/bin/sh
# Start the server as a brand-new user (empty home folder, no config) and check the page and API answer.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
home="$(mktemp -d)"; port="${PORT:-7791}"
HOME="$home" DASH_CONFIG="$home/none.json" python3 "$root/server.py" "$port" > "$home/server.log" 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true; rm -rf "$home"' EXIT
for _ in $(seq 1 30); do curl -s -o /dev/null "http://127.0.0.1:$port/" && break; sleep 1; done
fail() { echo "FAIL: $1"; echo "--- server log"; cat "$home/server.log"; exit 1; }
curl -s "http://127.0.0.1:$port/" | grep -q "<title>Hailback</title>" || fail "page did not load"
code="$(curl -s -m 60 -o "$home/sessions.json" -w '%{http_code}' "http://127.0.0.1:$port/api/sessions")"
[ "$code" = 200 ] || fail "/api/sessions returned $code"
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert isinstance(d['sessions'], list)" "$home/sessions.json" || fail "bad /api/sessions JSON"
[ -f "$home/.claude/dashboard-token" ] || fail "no dashboard key created on first run"
echo "smoke test passed"
