# Hailback for iPhone

A native iPhone app (SwiftUI + SwiftTerm, no webview) for the Hailback server on your Mac: the chat list, each chat
started with **New Chat** as a live terminal, buttons for what a chat is asking, rename and end. You install it
yourself from Xcode; it doesn't go through the App Store.

## Build and install

Needs a Mac with Xcode (with the iOS platform: Xcode → Settings → Components), `xcodegen` (`brew install xcodegen`)
and an Apple developer account signed in to Xcode (Settings → Accounts).

1. Connect the iPhone by USB once, unlock it, tap **Trust**, and turn on Developer Mode
   (Settings → Privacy & Security → Developer Mode; the iPhone restarts).
2. Run `ios/build-app.sh --install`. It generates the Xcode project, builds, signs with your team and installs on the
   connected iPhone (later also over Wi-Fi).
3. The first time, iOS may ask you to trust the developer: Settings → General → VPN & Device Management.

With a paid developer account an install keeps working for a year; with a free one, for 7 days (run the script
again). Options: `HB_TEAM` (team id, default: your Apple Development certificate's), `HB_BUNDLE_ID` (default
`dev.hailback.ios`; change it if that's taken for your team), `HB_DEVICE` (device id from `xcrun devicectl list devices`).

## Pair

The app connects like a paired phone (see [docs/ACCESS.md](../docs/ACCESS.md)): an HTTPS address the iPhone can
reach, either Tailscale Serve or the direct `https` listener on your Wi-Fi, and a one-time pairing link. Cloudflare
Tunnel + Access doesn't work in the app (its sign-in is a web page).

1. On the Mac, open http://127.0.0.1:7788 → Settings → Paired devices, enter that HTTPS address and create a link.
2. Copy it (with the same Apple Account, Universal Clipboard brings it to the iPhone), open the app, **Paste**,
   **Pair this iPhone**.

Unpair in the app's Settings, or revoke the device on the Mac.

## Connection: Wi-Fi first, then Tailscale or Cloudflare

The badge at the top of the chat list (and under each chat's title) shows how the app reaches the Mac right now: **Wi-Fi** (green), **Tailscale** (blue), **Cloudflare** (orange) or **Offline**. The label comes from the server: it says how each request actually arrived.

The app gets the Mac's addresses from the server (`endpoints` in the config, in that order, then the public address) and uses the first that answers and recognises this iPhone. It looks again when the network changes, when the app comes back to the front, after two failed requests in a row, and every 30 s while it's on a fallback, so it goes back to Wi-Fi as soon as it can. Settings → Connection lists every address and its state.

- **Tailscale:** add the Mac's `https://<computer>.<tailnet>.ts.net` address to `endpoints` (after the Wi-Fi one) and your login to `tailscale_users` (see [docs/ACCESS.md](../docs/ACCESS.md)). The iPhone needs the Tailscale app connected.
- **Cloudflare:** if Cloudflare Access is in front of the public address, tap **Sign in** next to it in Settings → Connection. It uses Safari's sign-in (Apple's sign-in sheet), so if you're already signed in to the dashboard in Safari it just goes through; the server hands the Access token back to the app (`/app/access-done`).

## Using it

- **Chats:** Needs you, Working, Idle (Settings), refreshed every 2 s while the app is open; swipe left to end one.
- **A chat:** tap the terminal for the keyboard; the bar above it has Esc, Ctrl, Tab and the arrow keys. Drag to
  scroll (full-screen apps like Claude Code get the scroll). The tmux window follows the last screen that was
  used, so the Mac's view resizes to the phone's width while you type here, and back when you use the Mac.
- **Approvals:** a chat that asks shows its choices as buttons above the terminal.
- **⋯ menu:** Rename, Reload terminal, End Chat.
- Chats in plain Terminal tabs have no live view; you can still answer their buttons and send a reply.

Not yet: notifications while the app is closed (that needs Apple push from the server), New Chat, attach file.

## Code

`ios/Hailback/` has the iPhone app; `API.swift`, `QueryFilter.swift` and `ApprovalBar.swift` are shared with the
Mac app from `macos/Sources/Hailback/`. `project.yml` describes the project for xcodegen; the generated
`Hailback.xcodeproj` isn't tracked.
