# Security

## What this tool can do

The dashboard **types into your Terminal tabs and presses keys**. Anyone who can use it can run commands
on your computer with your user's permissions: through an agent, or directly in a shell tab. Treat access to it
like SSH access to your computer.

## Safe defaults

- The server listens on `127.0.0.1` only. Nothing on your network can reach it unless you turn on an access
  option (see [docs/ACCESS.md](docs/ACCESS.md)).
- Any request that isn't from this computer needs the dashboard key (`~/.claude/dashboard-token`, created on first
  run with mode 600). Requests that arrive through a proxy (cloudflared, `tailscale serve`) always need it or a
  verified identity, even though they connect from 127.0.0.1.
- POST requests need the `X-Dash: 1` header and a same-origin `Origin`, which blocks cross-site requests and
  DNS rebinding.
- Cloudflare Access logins are checked by the server itself (RS256 signature, audience, issuer, expiry).

## Recommendations

- For remote access, prefer Tailscale or Cloudflare Tunnel + Access. Use `"listen": "lan"` only on networks
  you trust: it's plain HTTP.
- Keep the config, the key, the VAPID key and any tunnel token outside the repo, with mode 600.
- To sign every device out, delete `~/.claude/dashboard-token` and restart the server.
- Push notifications contain only the project folder name, never message text.

## Reporting a vulnerability

Please don't open a public issue. Use GitHub's private vulnerability reporting
("Security" tab → "Report a vulnerability") on this repository.
