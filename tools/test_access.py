"""Exercise the access checks without a live terminal or remote proxy."""
import http.client
import io
import json
import os
import sys
import tempfile
import threading
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
with tempfile.TemporaryDirectory() as directory:
    with patch.dict(os.environ, {"HOME": directory, "USERPROFILE": directory, "DASH_CONFIG": os.devnull}):
        import server


def request(headers, peer="127.0.0.1"):
    handler = object.__new__(server.H)
    handler.headers = headers
    handler.client_address = (peer, 12345)
    handler.connection = None
    handler.path = "/api/focus"
    handler.rfile = io.BytesIO()
    handler._send = lambda status, *_args, **_kwargs: status
    return handler


with patch.object(server, "TAILSCALE_USERS", {"test@example.invalid"}), patch.object(server, "focus_tab", return_value=True):  # privacy-ok: reserved test domain
    local = {"Host": "localhost:7788", "Origin": "http://localhost:7788", "X-Dash": "1"}
    assert request(local)._do_post() == 200
    assert request({**local, "Origin": "https://other.invalid"})._do_post() == 403
    assert request({**local, "X-Forwarded-Proto": "https"})._do_post() == 403
    assert request({**local, "Host": "other.invalid"})._do_post() == 403

    remote = {"Host": "test.invalid", "Origin": "https://test.invalid", "X-Dash": "1",
              "Tailscale-User-Login": "test@example.invalid", "X-Forwarded-Proto": "https"}  # privacy-ok: reserved test domain
    assert request(remote)._https()
    assert not request(remote, "192.0.2.10")._https()
    assert not request({**remote, "Cf-Ray": "test"})._https()
    assert not request({**remote, "X-Forwarded-Proto": "http"})._https()
    assert request({**remote, "Origin": "http://test.invalid"})._do_post() == 403
    assert request({**remote, "Origin": ""})._do_post() == 403
    cloudflare = {**remote, "Cf-Ray": "test", "Cf-Access-Jwt-Assertion": "test-assertion"}
    with patch.object(server, "access_ok", side_effect=lambda jwt: jwt == "test-assertion"):
        assert request(cloudflare)._https()
        assert not request(cloudflare, "192.0.2.10")._https()
        assert not request(cloudflare)._authed()
print("Access checks passed")

# Exercise the HTTP handler end to end with an isolated state file. The
# authenticated loopback proxy is represented by its request headers.
with tempfile.TemporaryDirectory() as directory, patch.object(server, "STATE_FILE", str(Path(directory) / "state.json")):
    with patch.object(server, "TAILSCALE_USERS", {"test@example.invalid"}):  # privacy-ok: reserved test domain
        with server.ThreadingHTTPServer(("127.0.0.1", 0), server.H) as httpd:
            thread = threading.Thread(target=httpd.serve_forever, daemon=True)
            thread.start()

            def call(method, path, headers, payload=None):
                with_headers = {**headers, "Content-Type": "application/json"}
                conn = http.client.HTTPConnection("127.0.0.1", httpd.server_port, timeout=5)
                try:
                    conn.request(method, path, None if payload is None else json.dumps(payload), with_headers)
                    response = conn.getresponse()
                    return response.status, response.getheader("Set-Cookie"), response.read()
                finally:
                    conn.close()

            try:
                assert call("GET", "/", local)[0] == 200
                assert call("GET", "/api/ping", remote)[0] == 401
                # the iPhone app's Cloudflare sign-in hand-off: only a verified Access token, only to the app's scheme
                st = "s" * 20
                with patch.object(server, "access_ok", side_effect=lambda jwt: jwt == "test-assertion"):
                    conn = http.client.HTTPConnection("127.0.0.1", httpd.server_port, timeout=5)
                    conn.request("GET", f"/app/access-done?state={st}", None, {**remote, "Cf-Ray": "t", "Cf-Access-Jwt-Assertion": "test-assertion"})
                    r = conn.getresponse(); r.read(); conn.close()
                    assert r.status == 302 and r.getheader("Location") == f"hailback://access?state={st}&token=test-assertion"
                    assert call("GET", f"/app/access-done?state={st}", {**remote, "Cf-Access-Jwt-Assertion": "forged"})[0] == 403
                    assert call("GET", "/app/access-done?state=x", {**remote, "Cf-Access-Jwt-Assertion": "test-assertion"})[0] == 403
                assert call("POST", "/api/pair/create", remote, {"origin": "https://test.invalid"})[0] == 403
                status, _, body = call("POST", "/api/pair/create", local, {"origin": "https://test.invalid"})
                assert status == 200
                code = json.loads(body)["url"].split("#")[1]
                payload = {"code": code, "name": "Test phone"}
                wrong = {**remote, "Host": "wrong.invalid", "Origin": "https://wrong.invalid"}
                assert call("POST", "/api/pair/redeem", wrong, payload)[0] == 403
                assert call("POST", "/api/pair/redeem", {**remote, "X-Forwarded-Proto": "http"}, payload)[0] == 403
                assert call("GET", "/pair", remote)[0] == 200
                status, cookie, _ = call("POST", "/api/pair/redeem", remote, payload)
                assert status == 200
                assert "Secure; HttpOnly; SameSite=Strict" in cookie
                assert call("POST", "/api/pair/redeem", remote, payload)[0] == 403
                paired = {**remote, "Cookie": cookie.split(";")[0]}
                assert call("GET", "/api/ping", paired)[0] == 200
                with patch.object(server, "focus_tab", return_value=True) as focus:
                    assert call("POST", "/api/focus", paired, {"tty": "test-tab"})[0] == 200
                    focus.assert_called_once_with("test-tab")
                with patch.object(server, "screen_choose", return_value={"ok": True}) as choose:
                    status, _, body = call("POST", "/api/screen-choose", paired, {"sid": "test-session", "index": 1})
                    assert status == 200 and json.loads(body)["ok"]
                    choose.assert_called_once_with("test-session", 1)
                subscription = {"endpoint": "https://push.invalid/test", "keys": {"p256dh": "test", "auth": "test"}}
                assert call("POST", "/api/push/subscribe", paired, {"subscription": subscription})[0] == 200
                with patch.object(server, "deliver", return_value={"app": ["phone:201"]}) as deliver:
                    status, _, body = call("POST", "/api/push/test", paired, {"app": True, "endpoint": subscription["endpoint"]})
                    assert status == 200 and json.loads(body)["ok"]
                    assert deliver.call_args.kwargs["endpoint"] == subscription["endpoint"]
                assert "key" not in json.loads(call("GET", "/api/endpoints", paired)[2])
                with patch.dict(server.CONFIG, {"public_url": "https://dash.example.com/x"}):  # the phone app's fallback
                    assert json.loads(call("GET", "/api/endpoints", paired)[2])["public"]["url"] == "https://dash.example.com"
                assert call("GET", "/api/devices", paired)[0] == 404
                devices = json.loads(call("GET", "/api/devices", local)[2])
                assert call("POST", "/api/devices/revoke", local, devices[0])[0] == 200
                assert call("GET", "/api/ping", paired)[0] == 401
                assert call("POST", "/api/focus", paired, {"tty": "test-tab"})[0] == 403
                assert not server.load_state()["webpush"]
                status, _, body = call("POST", "/api/pair/create", local, {"origin": "https://test.invalid"})
                assert status == 200
                expired = json.loads(body)["url"].split("#")[1]
                server._pairing_codes[expired] = ("https://test.invalid", 0)
                assert call("POST", "/api/pair/redeem", remote, {"code": expired})[0] == 403

                # legacy access no longer works: the old key link, Bearer key and "dash" cookie
                with patch.object(server, "TOKEN", "legacy-test-token"):
                    status, cookie, _ = call("GET", "/?k=legacy-test-token", remote)
                    assert status == 403 and not cookie, (status, cookie)
                    assert call("GET", "/api/ping", {**remote, "Authorization": "Bearer legacy-test-token"})[0] == 401
                    assert call("GET", "/api/ping", {**remote, "Cookie": "dash=legacy-test-token"})[0] == 401
                    assert call("POST", "/api/focus", {**remote, "Authorization": "Bearer legacy-test-token"}, {"tty": "x"})[0] == 403
                # an unpaired device over HTTPS gets the pairing page (a link or code can be pasted), not a dead end;
                # the API stays closed, and plain HTTP from elsewhere gets nothing useful
                status, _, body = call("GET", "/", remote)
                assert status == 403 and b"Pair this device" in body and b'name="code"' in body
                assert b"Pair this device" not in call("GET", "/api/sessions", remote)[2]
                assert b"Pair this device" not in call("GET", "/", {**remote, "X-Forwarded-Proto": "http"})[2]
                # a pasted code works once, like a link
                status, _, body = call("POST", "/api/pair/create", local, {"origin": "https://test.invalid"})
                pasted = json.loads(body)["url"]
                status, cookie, _ = call("POST", "/api/pair/redeem", remote, {"code": pasted.split("#")[1], "name": "App"})
                assert status == 200 and call("GET", "/api/ping", {**remote, "Cookie": cookie.split(";")[0]})[0] == 200
                assert call("POST", "/api/pair/redeem", remote, {"code": pasted.split("#")[1]})[0] == 403

                # a direct address under the paired host (endpoints): the cookie covers it, also for devices paired
                # before (re-issued with /api/endpoints); without such an endpoint it stays host-only
                with patch.object(server, "ENDPOINTS", [{"name": "Wi-Fi", "url": "https://lan.test.invalid:7789"}]):
                    status, _, body = call("POST", "/api/pair/create", local, {"origin": "https://test.invalid"})
                    code3 = json.loads(body)["url"].split("#")[1]
                    status, cookie3, _ = call("POST", "/api/pair/redeem", remote, {"code": code3, "name": "Phone"})
                    assert status == 200 and "Domain=test.invalid" in cookie3 and "SameSite=Strict" in cookie3, cookie3
                    token3 = {**remote, "Cookie": cookie3.split(";")[0]}
                    lan = {**token3, "Host": "lan.test.invalid:7789"}
                    assert call("GET", "/api/ping", lan)[0] == 200                         # recognised on the direct address
                    conn = http.client.HTTPConnection("127.0.0.1", httpd.server_port, timeout=5)
                    conn.request("GET", "/api/endpoints", None, token3)
                    r = conn.getresponse(); refreshed = r.getheader("Set-Cookie"); r.read(); conn.close()
                    assert refreshed and "Domain=test.invalid" in refreshed and cookie3.split(";")[0] in refreshed, refreshed
                    assert not call("GET", "/api/endpoints", remote)[1]                    # no cookie for unpaired requests
                with patch.object(server, "ENDPOINTS", [{"name": "Other", "url": "https://elsewhere.invalid:7789"}]):
                    status, _, body = call("POST", "/api/pair/create", local, {"origin": "https://test.invalid"})
                    code4 = json.loads(body)["url"].split("#")[1]
                    status, cookie4, _ = call("POST", "/api/pair/redeem", remote, {"code": code4})
                    assert "Domain=" not in cookie4, cookie4                               # not a subdomain: host-only
            finally:
                httpd.shutdown()
                thread.join()
print("HTTP pairing, control and revocation passed")
