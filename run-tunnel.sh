#!/bin/zsh
# Optional: run a Cloudflare Tunnel to the dashboard (your public hostname -> http://127.0.0.1:7788).
# Create the tunnel and its Access policy in Cloudflare first (docs/ACCESS.md); this only connects it.
# The token lives outside the repo (chmod 600) and is passed by env so it never shows in `ps`.
#   DASH_TUNNEL_TOKEN_FILE  path to the token file (default ~/.config/hailback/tunnel.token)
set -eu
token_file="${DASH_TUNNEL_TOKEN_FILE:-$HOME/.config/hailback/tunnel.token}"
[[ -r "$token_file" ]] || { echo "tunnel token not found: $token_file" >&2; exit 1; }
cloudflared="$(command -v cloudflared || true)"
for p in /opt/homebrew/bin/cloudflared /usr/local/bin/cloudflared; do
  [[ -n "$cloudflared" ]] || { [[ -x "$p" ]] && cloudflared="$p"; }
done
[[ -n "$cloudflared" ]] || { echo "cloudflared not found (brew install cloudflared)" >&2; exit 1; }
export TUNNEL_TOKEN="$(cat "$token_file")"
exec "$cloudflared" tunnel --no-autoupdate run
