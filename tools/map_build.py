#!/usr/bin/env python3
"""Build a Rubi-Ka planet map pack from the client's own terrain (tools/map_terrain.py).

Renders the colour terrain at several zoom levels, cuts each into 128px PNG tiles (stored
column by column, as the client expects) and writes <client>/cd_image/textures/PlanetMap/
SpiritechRubiKa/{spiritechrubika.txt, spiritechrubika.bin, coords.xml}. The image covers
exactly the Rubi-Ka world rectangle the client projects onto each level's MapRect, and the
zone offsets are Saavick's (the projection was measured with them), so character tracking
lines up.

Overlays (zone borders and names, whompahs, the game's area names) are drawn on every level;
the smallest gets the whompahs only (tools/map_overlay.py).

Dungeons: on the levels from x1.0 up, the canvas is widened to the right and Saavick's
dungeon column (floor plans with bosses and named enemies) is copied in from an installed
Saavick's Map pack (SaavicksMapHD preferred, else SaavicksMap; a level with no matching
source is enlarged from the nearest one). Each level's MapRect stays on the Rubi-Ka part, so
tracking is unchanged. Saavick's art is read from the client folder and only ends up in the
local pack, never in this repo.

Usage: tools/map_build.py [--dst DIR] [--name NAME] [--hd SCALE] [--no-overlay] [--no-dungeons]
"""
import argparse
import hashlib
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import map_terrain  # noqa: E402
import map_overlay  # noqa: E402
from map_hd import parse, stitch, tiles_of  # noqa: E402
from PIL import Image  # noqa: E402

TEX = 128
SAAVICK = map_terrain.SAAVICK_PX_PER_M
# Zoom levels as multiples of Saavick's largest level (0.19 px/m), plus HD (--hd). Each step
# about doubles the last: a jump from x0.25 straight to x1.0 was too far in.
LEVELS = (0.1, 0.25, 0.5, 1.0)
DUNGEONS_FROM = 1.0  # levels this big and up get Saavick's dungeon column
SAAVICK_PACKS = ("SaavicksMapHD", "SaavicksMap")  # cd_image/textures/PlanetMap/<folder>


def saavick_levels():
    """[(MapRect, (pack folder, level))] of the installed Saavick packs, preferred first."""
    found = []
    for folder in SAAVICK_PACKS:
        root = os.path.join(map_terrain.CLIENT, "cd_image/textures/PlanetMap", folder)
        txt = os.path.join(root, folder.lower() + ".txt")
        if os.path.exists(txt):
            for level in parse(txt)[1]:
                found.append((level["rect"], (root, level)))
    return found


def dungeon_column(rect_width, sources, cache={}):
    """Saavick's column right of the Rubi-Ka rectangle, scaled to a level whose MapRect is
    rect_width wide; None if no Saavick pack is installed."""
    if not sources:
        return None
    # Same rectangle width if a pack has it, else the biggest level, resized.
    exact = [s for s in sources if s[0][2] - s[0][0] == rect_width]
    rect, (root, level) = exact[0] if exact else max(sources, key=lambda s: s[0][2] - s[0][0])
    key = (root, rect)
    if key not in cache:
        data = open(os.path.join(root, os.path.basename(level["file"])), "rb").read()
        cache[key] = stitch(data, level).crop((rect[2], 0, level["size"][0], level["size"][1]))
    column = cache[key]
    ratio = rect_width / (rect[2] - rect[0])
    if abs(ratio - 1) > 1e-3:
        size = (round(column.width * ratio), round(column.height * ratio))
        column = column.resize(size, Image.NEAREST if ratio > 1 else Image.LANCZOS)
    return column


def add_dungeons(img, column):
    """img widened to the right with the dungeon column (black where neither reaches)."""
    out = Image.new("RGB", (img.width + column.width, max(img.height, column.height)), (0, 0, 0))
    out.paste(img, (0, 0))
    out.paste(column, (img.width, 0))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dst", default=os.path.join(map_terrain.CLIENT, "cd_image/textures/PlanetMap/SpiritechRubiKa"))
    ap.add_argument("--name", default="Rubi-Ka (Spiritech)")
    ap.add_argument("--hd", type=float, default=2.0, help="extra level, x Saavick's largest (0 = none)")
    ap.add_argument("--no-overlay", action="store_true", help="terrain only (no borders, names, whompahs)")
    ap.add_argument("--no-dungeons", action="store_true", help="leave out Saavick's dungeon column")
    args = ap.parse_args()
    sources = [] if args.no_dungeons else saavick_levels()
    if not args.no_dungeons and not sources:
        print("no Saavick's Map pack installed: building without dungeons", flush=True)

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
        if not args.no_overlay:
            img = map_overlay.draw(img, meta, factor, whompahs_only=factor < 0.25)
        rect = (0, 0, img.width, img.height)  # the Rubi-Ka rectangle: tracking projects onto it
        column = dungeon_column(img.width, sources) if factor >= DUNGEONS_FROM else None
        if column is not None:
            img = add_dungeons(img, column)
        (tx, ty), pngs = tiles_of(img, TEX)
        positions = []
        for png in pngs:
            key = hashlib.sha1(png).digest()
            if key not in stored:
                stored[key] = len(out)
                out += png
            positions.append(stored[key])
        levels.append(((tx * TEX, ty * TEX), (tx, ty), rect, positions))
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
