#!/bin/sh
# The Mac avatar: one right mood from many chats, the right updates, a window that drags, clicks and closes, keeps out of the way, and easy on the eyes.
# Needs macOS with Swift. Usage: tools/test_avatar_mac.sh [picture.png]  (of Buddy; also saves picture-light.png)
set -eu
cd "$(dirname "$0")/.."
src=macos/Sources/Hailback; out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
all() { for p in "$@"; do wait "$p"; done; }  # stops the script if one of them failed
swiftc -parse-as-library "$src/AvatarMood.swift" tools/avatar_check/mood.swift -o "$out/mood" & a=$!
swiftc -parse-as-library "$src/AvatarMood.swift" "$src/AvatarNews.swift" tools/avatar_check/news.swift -o "$out/news" & b=$!
swiftc -parse-as-library "$src/AvatarDodge.swift" tools/avatar_check/dodge.swift -o "$out/dodge" & c=$!
swiftc -parse-as-library "$src/AvatarMood.swift" "$src/AvatarRenderer.swift" "$src/AvatarDodge.swift" "$src/AvatarPanel.swift" tools/avatar_check/panel.swift -o "$out/panel" & d=$!
swiftc -O -parse-as-library "$src/AvatarMood.swift" "$src/AvatarRenderer.swift" tools/avatar_check/comfort.swift -o "$out/comfort" & e=$!
all $a $b $c $d $e
"$out/mood"
"$out/news"
"$out/dodge"
mkdir "$out/home"; CFFIXED_USER_HOME="$out/home" "$out/panel"  # its own home: your avatar switch stays as it is; alone, because it times things
# Lantern and Buddy in both themes, side by side (their time is simulated, so a busy Mac doesn't change the result)
pic="${1:-}"; light="${pic:+${pic%.png}-light.png}"
"$out/comfort" -avatarLook 0 > "$out/1" & a=$!
"$out/comfort" --day -avatarLook 0 > "$out/2" & b=$!
"$out/comfort" ${pic:+"$pic"} -avatarLook 3 > "$out/3" & c=$!
"$out/comfort" --day ${light:+"$light"} -avatarLook 3 > "$out/4" & d=$!
bad=0; for p in $a $b $c $d; do wait "$p" || bad=1; done
cat "$out/1" "$out/2" "$out/3" "$out/4"; exit $bad
