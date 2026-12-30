#!/usr/bin/env python3
"""Draws Ting's logo (design/*.svg) and the app icons from it. Needs rsvg-convert (librsvg).

A ting seen from above: a ring of standing stones around an open floor, and one of them stepping
forward to speak. Run: scripts/make-icon.py
"""
import json, math, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DESIGN = ROOT / "design"
ICONS = ROOT / "apple/Assets.xcassets/AppIcon.appiconset"
N = 9
SPEAKER = 1                    # counted clockwise from the top; its place in the ring is left open
RING = 312
STONES = [67, 0, 62, 70, 64, 69, 61, 68, 64]   # each stone's radius: uneven, as stones are
SPEAKING = (118, 104)          # the speaker's radius, and how far from the middle it stands

def stones(fill, speaker):
    out = []
    for i, size in enumerate(STONES):
        size, r = SPEAKING if i == SPEAKER else (size, RING)
        a = math.radians(360 / N * i)
        out.append(f'    <circle cx="{512 + r * math.sin(a):.1f}" cy="{512 - r * math.cos(a):.1f}" r="{size}" '
                   f'fill="{speaker if i == SPEAKER else fill}"/>')
    return "\n".join(out)

def svg(top, bottom, fill, speaker, shadow, frame=False, flood="#2a0705", clear=False):
    bg = '<rect width="1024" height="1024" fill="url(#bg)"/>' if not clear else ""
    art = f'  {bg}\n  <g filter="url(#shadow)">\n{stones(fill, speaker)}\n  </g>'
    if frame:  # the Mac's: a rounded tile with room around it
        art = ('  <g transform="translate(100 100) scale(0.8047)"><g clip-path="url(#tile)">\n' + art + "\n  </g></g>")
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <!-- Ting: a ring of stones, one stepping forward to speak (scripts/make-icon.py) -->
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="{top}"/>
      <stop offset="1" stop-color="{bottom}"/>
    </linearGradient>
    <clipPath id="tile"><rect width="1024" height="1024" rx="230"/></clipPath>
    <filter id="shadow" x="-20%" y="-20%" width="140%" height="140%">
      <feDropShadow dx="0" dy="12" stdDeviation="13" flood-color="{flood}" flood-opacity="{shadow}"/>
    </filter>
  </defs>
{art}
</svg>
'''

light = ("#c64434", "#8a2219", "#fbf4e8", "#f2b45a", 0.4)
FILES = {
    "logo": svg(*light),
    # on iOS's own charcoal, for showing it elsewhere
    "logo-dark": svg("#313131", "#141414", "#e9ddcb", "#f2b45a", 0.4, flood="#000000"),
    # the dark app icon has no background: iOS puts its charcoal behind it, as behind the others
    "logo-dark-icon": svg("", "", "#e9ddcb", "#f2b45a", 0.4, flood="#000000", clear=True),
    "logo-tinted": svg("#1c1c1c", "#0c0c0c", "#9a9a9a", "#ffffff", 0.5, flood="#000000"),
    "logo-mac": svg(*light, frame=True),
    "logo-mac-dark": svg("#313131", "#141414", "#e9ddcb", "#f2b45a", 0.4, flood="#000000", frame=True),   # the README's, in dark mode
}
DESIGN.mkdir(exist_ok=True)
ICONS.mkdir(parents=True, exist_ok=True)
for name, text in FILES.items():
    (DESIGN / f"{name}.svg").write_text(text)

def png(name, px, out):
    subprocess.run(["rsvg-convert", "-w", str(px), "-h", str(px), str(DESIGN / f"{name}.svg"), "-o", str(ICONS / out)], check=True)

for old in ICONS.glob("*.png"):
    old.unlink()
images = []
for name, out, look in (("logo", "icon-1024.png", None), ("logo-dark-icon", "icon-1024-dark.png", "dark"),
                        ("logo-tinted", "icon-1024-tinted.png", "tinted")):
    png(name, 1024, out)
    image = {"idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": out}
    if look:
        image["appearances"] = [{"appearance": "luminosity", "value": look}]
    images.append(image)
for px in (16, 32, 64, 128, 256, 512, 1024):
    png("logo-mac", px, f"mac-{px}.png")
for pt in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        images.append({"idiom": "mac", "size": f"{pt}x{pt}", "scale": f"{scale}x", "filename": f"mac-{pt * scale}.png"})
(ICONS / "Contents.json").write_text(json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
