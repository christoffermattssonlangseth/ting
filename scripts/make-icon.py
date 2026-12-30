#!/usr/bin/env python3
"""Placeholder app icon: a white speech bubble on Ting red. Writes the asset catalog's PNGs."""
import json, os, struct, sys, zlib

def png(path, size):
    S = size
    red = (184, 51, 42)
    rows = []
    cx, cy, rx, ry = 0.5 * S, 0.45 * S, 0.33 * S, 0.25 * S
    for y in range(S):
        row = bytearray([0])
        for x in range(S):
            px, py = x + 0.5, y + 0.5
            inside = ((px - cx) / rx) ** 2 + ((py - cy) / ry) ** 2 <= 1
            # the tail: a triangle under the bubble's lower left
            ax, ay, bx, by, tx, ty = 0.33 * S, 0.60 * S, 0.47 * S, 0.66 * S, 0.27 * S, 0.80 * S
            d = (by - ty) * (ax - tx) + (tx - bx) * (ay - ty)
            if d:
                l1 = ((by - ty) * (px - tx) + (tx - bx) * (py - ty)) / d
                l2 = ((ty - ay) * (px - tx) + (ax - tx) * (py - ty)) / d
                inside = inside or (l1 >= 0 and l2 >= 0 and 1 - l1 - l2 >= 0)
            row += bytes((255, 255, 255) if inside else red)
        rows.append(bytes(row))
    raw = b"".join(rows)
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", S, S, 8, 2, 0, 0, 0)) \
        + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    open(path, "wb").write(data)

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
images = [{"idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "icon-1024.png"}]
png(os.path.join(out, "icon-1024.png"), 1024)
for pt in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        px = pt * scale
        name = f"mac-{px}.png"
        if not os.path.exists(os.path.join(out, name)):
            png(os.path.join(out, name), px)
        images.append({"idiom": "mac", "size": f"{pt}x{pt}", "scale": f"{scale}x", "filename": name})
json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, open(os.path.join(out, "Contents.json"), "w"), indent=2)
