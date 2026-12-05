# Security

## What this tool can do

The dashboard **types into your Terminal tabs and presses keys**. Anyone who can use it can run commands
on your computer with your user's permissions: through an agent, or directly in a shell tab. Treat access to it
like SSH access to your computer.

## Safe defaults

- Hailback listens on loopback by default. See the [access guide](docs/ACCESS.md) for remote setup.
- Remote dashboard requests require HTTPS and a paired device. Hailback checks Cloudflare Access assertions or Tailscale identity for proxied requests.
- Remote writes require the dashboard request header and an approved HTTPS origin.
- Pairing codes expire after five minutes and can be used once. Devices have independent HTTP-only secure cookies. Revoke a device from the host dashboard.
- Notification previews can include project or tab names. Control notification delivery in Settings.

## Reporting a vulnerability

Please don't open a public issue. Use GitHub's private vulnerability reporting
("Security" tab → "Report a vulnerability") on this repository.
