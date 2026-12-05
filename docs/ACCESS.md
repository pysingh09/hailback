# Connect a phone or remote browser

Hailback listens on `127.0.0.1:7788` by default. Open that address on the host computer to use Hailback or manage paired devices.

## Private access with Tailscale

1. Install or update Tailscale on the host and phone, then sign in to your tailnet. Use Tailscale **1.106.4 or newer** on the host. Run `tailscale version` to check, and use the [supported update method](https://tailscale.com/kb/1067/update) for your install.
2. Keep Hailback on loopback and run `tailscale serve --bg 7788` on the host. Copy the HTTPS address shown by `tailscale serve status`. Use Serve for private access.
3. Add your Tailscale login to `tailscale_users` in `~/.config/hailback/config.json` and restart Hailback. Restrict access to the Serve address using your tailnet policy.
4. On the host, open **Settings → Paired devices**, enter the HTTPS address, and create a pairing link. Install `qrencode` on the host (for example, `brew install qrencode`) to show a QR code, or open the link on your phone. Name the phone and choose **Pair device** within five minutes. Each code works once.
5. To check push, enable notifications on the phone, then use **Settings → Send a test notification**. On iOS, add the dashboard to the Home Screen first. Try an approval in a disposable terminal session and confirm it reached the intended tab.
6. To revoke the phone, choose **Revoke** beside its name in **Paired devices** on the host. The next request from that phone must be denied. Sessions also expire after 30 days.

After upgrading from shared-key access, open the dashboard again on each paired device to register its notification subscription.

The host has to be awake. Run `tailscale serve --https=443 off` to stop serving the dashboard remotely.

## Other access options

- **Cloudflare Tunnel + Access.** Set `access_team_domain` and `access_aud_file` and enable Access for the dashboard hostname. Hailback verifies the Access assertion. Sign in at that hostname before opening the pairing link. Pairing is required after signing in.
- **Direct HTTPS.** Configure the optional `https` listener with a trusted certificate and key. Pair against that exact HTTPS address. Devices pair separately for each hostname. A configured alternate endpoint is used only when the browser can present an accepted session cookie there.
- **SSH port forwarding.** Run `ssh -N -L 7788:127.0.0.1:7788 <user>@<host>`, then open `http://localhost:7788` on the SSH client. The connection is encrypted by SSH and the dashboard sees a local request. Treat SSH access to the host as dashboard access.

Plain HTTP LAN access and legacy `?k=` links no longer grant dashboard access. Tailscale or Cloudflare identifies the incoming connection, and Hailback requires its own device session for remote requests.
