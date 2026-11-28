#!/usr/bin/env python3
"""Build a Rubi-Ka planet map pack from the client's own terrain (tools/map_terrain.py).

Renders the colour terrain at several zoom levels, cuts each into 128px PNG tiles (stored
column by column, as the client expects) and writes <client>/cd_image/textures/PlanetMap/
SpiritechRubiKa/{spiritechrubika.txt, spiritechrubika.bin, coords.xml}. The image covers
exactly the Rubi-Ka world rectangle the client projects onto each level's MapRect, and the
zone offsets are Saavick's (the projection was measured with them), so character tracking
lines up.

Overlays (zone borders and names, whompahs, the game's area names) are drawn on every level
but the smallest (tools/map_overlay.py).

Usage: tools/map_build.py [--dst DIR] [--name NAME] [--hd SCALE] [--no-overlay]
"""
import argparse
import hashlib
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import map_terrain  # noqa: E402
import map_overlay  # noqa: E402
from map_hd import tiles_of  # noqa: E402

TEX = 128
SAAVICK = map_terrain.SAAVICK_PX_PER_M
# Zoom levels as multiples of Saavick's largest level (0.19 px/m): his three, plus HD.
LEVELS = (0.1, 0.25, 1.0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dst", default=os.path.join(map_terrain.CLIENT, "cd_image/textures/PlanetMap/SpiritechRubiKa"))
    ap.add_argument("--name", default="Rubi-Ka (Spiritech)")
    ap.add_argument("--hd", type=float, default=2.0, help="extra level, x Saavick's largest (0 = none)")
    ap.add_argument("--no-overlay", action="store_true", help="terrain only (no borders, names, whompahs)")
    args = ap.parse_args()

    folder = os.path.basename(args.dst.rstrip("/"))
    stem = folder.lower()
    factors = list(LEVELS) + ([args.hd] if args.hd > 0 else [])
    out = bytearray()
    stored = {}
    levels = []
    for factor in factors:
        scale = SAAVICK * factor
        meta = {}
        img = map_terrain.render(map_terrain.options(scale=scale), meta=meta)
        if not args.no_overlay and factor >= 0.25:
            img = map_overlay.draw(img, meta, factor)
        (tx, ty), pngs = tiles_of(img, TEX)
        positions = []
        for png in pngs:
            key = hashlib.sha1(png).digest()
            if key not in stored:
                stored[key] = len(out)
                out += png
            positions.append(stored[key])
        levels.append(((tx * TEX, ty * TEX), (tx, ty), (0, 0, img.width, img.height), positions))
        print(f"level x{factor}: {img.size} -> {tx}x{ty} tiles", flush=True)

    os.makedirs(args.dst, exist_ok=True)
    open(os.path.join(args.dst, stem + ".bin"), "wb").write(out)
    lines = [f'Name "{args.name}"', "Type Rubika", f"CoordsFile {folder}/coords.xml"]
    for size, tiles, rect, positions in levels:
        lines += ["", f"File {folder}/{stem}.bin", f"TextureSize {TEX}", "",
                  "Size %d %d" % size, "Tiles %d %d" % tiles, "MapRect %d %d %d %d" % rect]
        lines += [f"FilePos {p}" for p in positions]
    open(os.path.join(args.dst, stem + ".txt"), "w", encoding="latin-1").write("\n".join(lines) + "\n")
    shutil.copy(map_terrain.options().coords, os.path.join(args.dst, "coords.xml"))
    print(f"wrote {args.dst} ({len(out) / 1e6:.0f} MB, {len(levels)} levels)")


if __name__ == "__main__":
    sys.exit(main())
