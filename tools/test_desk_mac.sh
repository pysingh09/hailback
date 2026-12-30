#!/bin/sh
# The Desk's queue in the Mac app. Needs macOS with Swift.
set -eu
cd "$(dirname "$0")/.."
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
swiftc -parse-as-library macos/Sources/Hailback/DeskModel.swift macos/Sources/Hailback/Delivery.swift tools/desk_check/queue.swift -o "$out/queue"
"$out/queue"
