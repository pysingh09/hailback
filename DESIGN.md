# Hailback design rules

The look follows the character of Raycast's site (reference: `design-md/raycast` in VoltAgent/awesome-design-md, MIT):
near-black layers, hairlines instead of shadows, keycaps, and colour only where it means something. Don't use Raycast's
logo, artwork, red stripes, product names or icons. Mac app first; the web page and the iPhone app's own screens still
have their old look.

The values live in `macos/Sources/Hailback/Look.swift` (app) and `Theme.swift` (terminal). Use them; no raw colours in views.

## Colours (dark / light)
| Name | Dark | Light | For |
|---|---|---|---|
| canvas | 07080A | FFFFFF | the terminal's page |
| surface | 0D0D0D | F7F7F8 | sidebar, tabs, toolbar |
| card | 121212 | FFFFFF | approval bar, floating buttons, cards |
| raised | 1B1C1E | EDEDEF | buttons, the open chat's tab |
| hairline | 242728 | E2E2E5 | every border and divider |
| ink / muted | F4F4F6 / 9C9C9D | 1A1A1A / 626266 | text |
| needs (yellow) | FFC533 | 7A4F00, dots E59A00 | waiting on you, warnings |
| works (green) | 59D499 | 0A7A3B, dots 22A565 | working, healthy |
| news (blue) | 57C1FF | 1757AC, dots 2B7DE0 | finished and not seen yet, switched on |
| bad (red) | FF6161 | B62E30 | failed, critical |

- Raycast has no light theme. Ours keeps the white page and Claude desktop's text colours, with the same shapes as dark.
- Text is at least 4.5:1 on its background; terminal text at least 5:1.

## Shapes and parts
- Corners: 4 for keycaps and tags, 6 for buttons, tabs and rows, 10 for cards. No shadows.
- One solid main button per bar (white in dark, black in light). The others are quiet, with a hairline.
- Show the shortcut next to what it does (`Keycap`, or small inside a button).
- A bar that waits on you has a 2 pt yellow edge, not a coloured background.
- Fonts: the Mac's own (SF Pro, SF Mono).

## Avatar
Dark theme: light in near-black glass. Light theme: ink in pale glass, dark eyes. It follows the app's Auto / Light / Dark
setting and fades over. Feeling colours are the same in both, because they carry meaning.
Check both with `tools/test_avatar_mac.sh picture.png`.
