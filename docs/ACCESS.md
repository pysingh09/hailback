# Ways to reach the dashboard

The server always listens on this computer. Everything else is an option you turn on. Pick any mix.
Settings go in the private config (`~/.config/hailback/config.json`, or the path in `DASH_CONFIG`).
Command-line arguments override the config: `server.py [port] [--lan]`.

| Option | Reach | Encrypted | How you sign in | Turn on |
|---|---|---|---|---|
| **This computer** (default) | this computer only | n/a (loopback) | nothing | always on: `http://127.0.0.1:7788` |
| **Local network** | devices on the same Wi-Fi | no (plain HTTP) | dashboard key, once per device | `"listen": "lan"` (or `--lan`) |
| **Tailscale** (recommended for private remote use) | your tailnet devices, anywhere | yes (HTTPS, WireGuard) | your Tailscale login | `tailscale serve` + `"tailscale_users"` |
| **Cloudflare Tunnel + Access** | any browser, anywhere | yes | Cloudflare Access login | tunnel + `"access_team_domain"` |
| **SSH port forward** | any machine with SSH to this computer | yes | SSH key | nothing on the server |

## Config keys

```json
{
  "port": 7788,
  "listen": "local",
  "tailscale_users": ["you@example.com"],
  "endpoints": [{"name": "Tailscale", "url": "https://<computer>.<tailnet>.ts.net"}],
  "page_origins": [],
  "access_team_domain": "<team>.cloudflareaccess.com",
  "access_aud_file": "~/.config/hailback/access.aud"
}
```

## The options

**This computer.** Open `http://127.0.0.1:7788` or `http://localhost:7788`. You don't need a key. It works with no internet.
Only a request with Host `127.0.0.1`/`localhost` and no proxy headers counts as local, which blocks DNS rebinding.

**Local network.** `"listen": "lan"` also binds the Wi-Fi address. On each device, open
`http://<computer>.local:7788/?k=<key>` once (the key is in `~/.claude/dashboard-token`). The page saves it
as an HttpOnly cookie and removes it from the address. Use this only on networks you trust: it's plain HTTP.
iPhone push and the Home Screen app need HTTPS, so they don't work this way.
To sign out every device, delete the token file and restart.

**Tailscale.** Keep `listen` on `local` and let Tailscale publish it to your devices over HTTPS:

```sh
tailscale serve --bg 7788          # https://<computer>.<tailnet>.ts.net
tailscale serve status             # check
tailscale serve --https=443 off    # turn off
```

Add your Tailscale login to `tailscale_users`, and those users get in with no key. `tailscale serve` sets
`Tailscale-User-Login` for the tailnet user it verified. Anyone else needs the key.
Requests that came through Cloudflare (they carry `Cf-Ray`) can never use this path. Don't use
`tailscale funnel`: that publishes to the whole internet.

**Cloudflare Tunnel + Access.** A public hostname with a login page in front. `run-tunnel.sh` connects the
tunnel. The server checks the `Cf-Access-Jwt-Assertion` token itself (signature, audience, issuer, expiry).
Optional: `DASH_ACCESS_EMAILS` limits it to certain emails.

**SSH port forward.** No server changes:

```sh
ssh -N -L 7788:127.0.0.1:7788 <user>@<computer>   # then open http://localhost:7788 on that machine
```

The dashboard sees a local request, so treat SSH access to this computer as dashboard access.

**Direct on your Wi-Fi, with HTTPS.** If you normally open the dashboard through a tunnel (say
`https://dash.example.com` behind Cloudflare Access), your phone can still talk to the computer directly while
it's on the same Wi-Fi. It's faster, and it keeps working if the internet is down. Browsers only let an HTTPS
page call another HTTPS address, so the direct address needs a real certificate:

1. A DNS name for the computer's local address, e.g. an `A` record `lan.example.com → 192.168.1.20`,
   **DNS only** (not proxied). A private IP in public DNS is fine; some routers block such answers
   ("DNS rebinding protection"), so check `dig lan.example.com` from your network.
2. A certificate for that name, e.g. Let's Encrypt with a DNS challenge (`lego --dns cloudflare …`), which works
   without opening anything to the internet. Renew it automatically.
3. Config:
   ```json
   "https": {"port": 7789, "cert": "~/.config/hailback/tls/fullchain.pem", "key": "~/.config/hailback/tls/key.pem"},
   "endpoints": [{"name": "Wi-Fi", "url": "https://lan.example.com:7789"}],
   "page_origins": ["https://dash.example.com"]
   ```
4. Keep the computer's local address fixed (a DHCP reservation in the router), or update the DNS record when it changes.

How it signs in: every request on the HTTPS port needs the dashboard key. The page gets it from
`/api/endpoints` over its already signed-in connection and sends it as `Authorization: Bearer …` to the direct
address (no cookies across addresses). Only your page's own address may call it cross-origin, and the HTTPS
port never treats a request as "this computer". Away from home the direct address doesn't answer, and the page
uses the tunnel as before.

## Automatic connection (direct when you can, otherwise the usual address)

You can open the app from any address (the installed app, the local URL, or your public domain). If you list
direct addresses in `endpoints`, the page picks the closest path to the computer by itself:

1. On load, it tries each address in `endpoints` in order with `GET /api/ping` (1.5 s limit). It uses the first
   one that answers **and** recognises you **and** is the same install (`/api/ping` returns an install id
   derived from the key, so a different dashboard never gets picked).
2. If none answers, it uses the address the page was opened from (for example the Cloudflare domain).
3. Any failed request on a direct address falls back to the page's own address straight away, so you never
   see an error. While on the fallback, it looks again every 20 s, and on `online`, on a network change, and
   when the app comes back to the foreground. Otherwise it checks every 2 min.
4. On the computer itself (`127.0.0.1`/`localhost`) it skips all this: nothing is closer.

Settings → About → **Connection** shows the path in use (for example `Direct · Tailscale (12 ms)`).
Install, login, and push notifications always stay on the address you opened, so the installed app doesn't change.

What a direct address needs:
- **HTTPS if the page is HTTPS.** Browsers block an HTTPS page from calling plain HTTP (mixed content), so an
  `http://<computer>.local` address is only used when the page itself was opened over HTTP. Tailscale
  (`tailscale serve`) gives a real HTTPS name.
- **It has to recognise you on its own.** The key cookie is `SameSite=Strict` and isn't sent to a different
  site. Use `tailscale_users`, so your Tailscale login is enough.
- Cross-origin calls are allowed only from this dashboard's own page addresses: the `public_url`, the
  `endpoints`, loopback, and any extra `page_origins`. Preflights from anywhere else get a 403. The server also
  answers Chrome's Private Network Access preflight for those origins.

## Rules that hold for every option

- Every request that isn't local needs one of: a Cloudflare Access token, an allowed Tailscale login, or the key cookie.
- POSTs also need `X-Dash: 1` and an `Origin` that is this address or one of the dashboard's own page addresses.
- Requests that carry proxy headers count as remote even when they connect from 127.0.0.1.
- The computer has to be awake for any option to work.
