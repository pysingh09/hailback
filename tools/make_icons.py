#!/usr/bin/env python3
"""Draw the app icons (stdlib only): three dots in the dashboard's role colours
(needs you / working / idle) on the night palette. Run once; writes ../icons/*.png."""
import os, struct, zlib

BG = (0x1a, 0x17, 0x12)
DOTS = [(0xcf, 0x9b, 0x5e), (0x6a, 0x8a, 0x8f), (0x8f, 0x9b, 0x69)]  # need, work, idle (Midnight Warm)
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "icons")


def png(path, size, pixels):
    raw = b"".join(b"\x00" + bytes(c for px in row for c in px) for row in pixels)
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    data = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))
    open(path, "wb").write(data)


def draw(size, safe=1.0):
    """safe < 1 shrinks the dots into the centre (maskable icons get cropped to a circle)."""
    ss = 4  # supersample for smooth edges
    r = size * 0.105 * safe
    cy = size / 2
    gap = size * 0.27 * safe
    centres = [(size / 2 - gap, cy), (size / 2, cy), (size / 2 + gap, cy)]
    rows = []
    for y in range(size):
        row = []
        for x in range(size):
            acc = [0, 0, 0]
            for sy in range(ss):
                for sx in range(ss):
                    px, py = x + (sx + .5) / ss, y + (sy + .5) / ss
                    col = BG
                    for (cx, cyy), dc in zip(centres, DOTS):
                        if (px - cx) ** 2 + (py - cyy) ** 2 <= r * r:
                            col = dc
                    for i in range(3):
                        acc[i] += col[i]
            row.append(tuple(a // (ss * ss) for a in acc))
        rows.append(row)
    return rows


os.makedirs(OUT, exist_ok=True)
for name, size, safe in [("icon-180.png", 180, 1.0), ("icon-192.png", 192, 1.0),
                         ("icon-512.png", 512, 1.0), ("maskable-512.png", 512, 0.78)]:
    png(os.path.join(OUT, name), size, draw(size, safe))
    print("wrote", name)
