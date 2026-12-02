#!/usr/bin/env python3
"""Render a Rubi-Ka relief map from the client's own terrain shading maps.

Data (all from the installed client):
  cd_image/rdb.db rdb_1000009  one CHGA record per playfield ("AnarchyGroundDataDB_t"):
                               'CHGA', u32 size, u32 1, u16 W, u16 H (4 m cells), f32 4.0,
                               f32 0.2, u16 texture count + that many ground texture ids, a
                               typed field dump, then [u32 length][zlib] blocks of B x B cells
                               (B = 16/32/64): heights (B+1)^2 u8, tile map B*B u16 (low byte =
                               index into the texture list, high byte = rotation), building map
                               4 bit/cell. Blocks run row by row from the south-west corner.
  cd_image/rdb.db rdb_1010022  ground textures by id: 24-byte name, then a 64x64 JPEG
                               (rdb_1010006 = the same at 256x256).
  cd_image/rdb.db rdb_1000007  per playfield: 6 u32 offsets, then six greyscale PNG shading
                               maps (the terrain lit from six sun angles). Each is W/2 columns
                               by H rows of real data (padded to a power-of-two-ish size),
                               row 0 = the zone's south edge.
  textures/PlanetMap/<map>/coords.xml  zone offsets: global = offset + local (outdoor zones
                               have scale 1).
Zones are placed in global coordinates, so the result lines up with any Rubi-Ka map pack.
The default projection is Saavick's Map's largest level (measured in-game): one world
rectangle X 31022.08..49772.90, Z 48995.01 (top)..24880.00 (bottom).

Usage: tools/map_terrain.py OUT.png [--scale PX_PER_M] [--sun 0-5|avg] [--colour] [--coords FILE]
--colour colours each cell by its ground texture's average colour, shaded by the relief;
underwater ground (texture "shallows") is painted as water unless --no-water.
"""
import argparse
import io
import os
import re
import sqlite3
import struct
import sys
import math
import zlib

import numpy as np
from PIL import Image, ImageChops, ImageOps

Image.MAX_IMAGE_PIXELS = None
CLIENT = os.environ.get("SPIRITECH_CLIENT", os.path.expanduser("~/Games/spiritech/client"))
CELL = 4.0  # metres per terrain grid cell
WATER = (52, 96, 142)
WATER_TEXTURES = {"shallows", "shadow_underwater"}
FLAT_SHADE = 142.8  # shading value of flat open ground (the shading maps' common top value)
CITY_CELLS = 300 * 300  # zones this small are cities: their own water only
SEA_U16 = 2048  # 16-bit height zones: open sea floor lies below this
WORLD = (31022.08, 49772.90, 48995.01, 24880.00)  # x0, x1, z_top, z_bottom (Saavick level 2)
SAAVICK_PX_PER_M = (3780 - 220) / (WORLD[1] - WORLD[0])  # 0.18986


def shading_maps(blob):
    """The six PNGs after a table of six u32 end offsets (the first starts at byte 24).
    A map that won't decode (The Reck's sun 2 is corrupt in the client data) is None."""
    ends = struct.unpack_from("<6I", blob, 0)
    out, start = [], 24
    for end in ends:
        try:
            img = Image.open(io.BytesIO(blob[start:end]))
            img.load()
            out.append(img.convert("L"))
        except Exception:
            out.append(None)
        start = end
    return out


def chga_blocks(d):
    """[u32 compressed length][zlib] blocks, in order."""
    out, i = [], 28
    while i < len(d) - 2:
        if d[i] == 0x78 and d[i + 1] in (0x01, 0x5e, 0x9c, 0xda):
            n = struct.unpack_from("<I", d, i - 4)[0]
            if 2 <= n <= len(d) - i:
                try:
                    out.append(zlib.decompress(d[i:i + n]))
                    i += n
                    continue
                except zlib.error:
                    pass
        i += 1
    return out


def block_layout(first):
    """(B, bytes per height) from the first block: heights are (B+1)^2 u8 or u16 values."""
    for size in (16, 32, 64, 128):
        for depth in (1, 2):
            if len(first) == (size + 1) ** 2 * depth:
                return size, depth
    return None, None


def heights(d, padded_width):
    """Height grid H x W (row 0 = south), or None: uint8, or uint16 in zones with finer
    heights (Coast of Peace). Each (B+1)^2 block is a 2-D difference grid: first value
    absolute, heights = running sums along x then y, modulo 2^8 / 2^16."""
    w, h = struct.unpack_from("<HH", d, 12)
    bl = chga_blocks(d)
    if not bl:
        return None
    size, depth = block_layout(bl[0])
    if not size:
        return None
    blocks = [r for r in bl if len(r) == (size + 1) ** 2 * depth]
    bw = max(math.ceil(w / size), padded_width // size)
    bh = len(blocks) // bw
    span = 256 ** depth
    grid = np.zeros((bh * size, bw * size), dtype=np.uint16 if depth == 2 else np.uint8)
    for k, raw in enumerate(blocks[:bw * bh]):
        a = np.frombuffer(raw, dtype="<u2" if depth == 2 else np.uint8).reshape(size + 1, size + 1).astype(np.int64)
        block = (np.cumsum(np.cumsum(a, axis=1), axis=0) % span).astype(grid.dtype)
        bx, by = k % bw, k // bw
        grid[by * size:(by + 1) * size, bx * size:(bx + 1) * size] = block[:size, :size]
    return grid[:h, :w]


def tile_indices(d, padded_width):
    """(texture ids, uint8 index grid H x W, row 0 = south). Blocks fill rows of the padded
    grid; its width is the shading map's (x 2), not just W rounded up to a block."""
    w, h = struct.unpack_from("<HH", d, 12)
    n = struct.unpack_from("<H", d, 24)[0]
    ids = struct.unpack_from("<%dH" % n, d, 26)
    bl = chga_blocks(d)
    size, _ = block_layout(bl[0])
    tiles = [r for r in bl if len(r) == size * size * 2]
    bw = max(math.ceil(w / size), padded_width // size)
    bh = len(tiles) // bw
    grid = np.zeros((bh * size, bw * size), dtype=np.uint16)
    for k, raw in enumerate(tiles[:bw * bh]):
        bx, by = k % bw, k // bw
        grid[by * size:(by + 1) * size, bx * size:(bx + 1) * size] = np.frombuffer(raw, dtype="<u2").reshape(size, size)
    return ids, (grid[:h, :w] & 0xFF).astype(np.uint8)


class Textures:
    """Average colour per ground texture id."""
    def __init__(self, db):
        self.db, self.cache = db, {}

    def colour(self, tid):
        if tid not in self.cache:
            row = (self.db.execute("select data from rdb_1010022 where id=?", (tid,)).fetchone()
                   or self.db.execute("select data from rdb_1010006 where id=?", (tid,)).fetchone())
            rgb = (128, 128, 128)
            if row:
                try:
                    img = Image.open(io.BytesIO(bytes(row[0])[24:])).convert("RGB")
                    rgb = tuple(int(v) for v in np.asarray(img).reshape(-1, 3).mean(0))
                except Exception:
                    pass
            self.cache[tid] = rgb
        return self.cache[tid]

    def name(self, tid):
        row = self.db.execute("select substr(data, 1, 24) from rdb_1010006 where id=?", (tid,)).fetchone()
        return bytes(row[0]).split(b"\0")[0].decode("latin-1") if row else ""

    def water_mask(self, ids):
        mask = np.zeros(256, dtype=bool)
        for i, tid in enumerate(ids[:256]):
            mask[i] = self.name(tid) in WATER_TEXTURES
        return mask

    def palette(self, ids):
        pal = np.full((256, 3), 128, dtype=np.uint8)
        for i, tid in enumerate(ids[:256]):
            pal[i] = self.colour(tid)
        return pal


def pick(maps, sun):
    """The requested sun angle, else the nearest one that decoded."""
    for k in sorted(range(5), key=lambda i: abs(i - sun)):
        if maps[k] is not None:
            return maps[k]
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--scale", type=float, default=SAAVICK_PX_PER_M, help="pixels per metre")
    ap.add_argument("--sun", default="2", help="which shading map (0-5) or 'avg' of 0-4")
    ap.add_argument("--colour", action="store_true", help="colour by ground texture")
    ap.add_argument("--no-water", action="store_true", help="with --colour: leave riverbeds brown")
    ap.add_argument("--overlay", action="store_true", help="draw zone borders/names, whompahs, places")
    ap.add_argument("--coords", default=os.path.join(CLIENT, "cd_image/textures/PlanetMap/SaavicksMap/coords.xml"))
    args = ap.parse_args()
    meta = {}
    canvas = render(args, verbose=True, meta=meta)
    if args.overlay:
        import map_overlay
        canvas = map_overlay.draw(canvas, meta, args.scale / SAAVICK_PX_PER_M)
    canvas.save(args.out)
    print(f"wrote {args.out} {canvas.size}")


def options(**values):
    """Render options for callers (tools/map_build.py), with main()'s defaults."""
    base = dict(scale=SAAVICK_PX_PER_M, sun="avg", colour=True, no_water=False, overlay=False,
                coords=os.path.join(CLIENT, "cd_image/textures/PlanetMap/SaavicksMap/coords.xml"))
    base.update(values)
    return argparse.Namespace(**base)


def rect_depth(rect, gx, gy):
    """Distance in from the nearest edge of rect (left, top, right, bottom), per pixel."""
    l, t, r, b = rect
    return np.minimum(np.minimum(gx - l, r - 1 - gx), np.minimum(gy - t, b - 1 - gy))


def split_overlap(new, old, gx, gy):
    """Pixels of the overlap of rects `new` and `old` that go to `new`: the overlap is cut
    in half across its narrow side (or across the side where `new` sits inside `old`), and
    `new` gets the half nearer its own middle. A zone that lies wholly inside another (or
    spans it) takes the pixels it lies deeper inside, as before."""
    nl, nt, nr, nb = new
    ol, ot, or_, ob = old
    inside_x, inside_y = ol <= nl and nr <= or_, ot <= nt and nb <= ob
    spans_x, spans_y = nl <= ol and or_ <= nr, nt <= ot and ob <= nb
    across_y = (inside_x or spans_x) and not (inside_y or spans_y)  # stacked: cut along y
    across_x = (inside_y or spans_y) and not (inside_x or spans_x)
    if not (across_x or across_y or inside_x or inside_y or spans_x or spans_y):
        across_y = min(nb, ob) - max(nt, ot) < min(nr, or_) - max(nl, ol)
        across_x = not across_y
    if across_y:
        mid = (max(nt, ot) + min(nb, ob)) / 2
        return gy >= mid if nt + nb > ot + ob else gy < mid
    if across_x:
        mid = (max(nl, ol) + min(nr, or_)) / 2
        return gx >= mid if nl + nr > ol + or_ else gx < mid
    return rect_depth(new, gx, gy) > rect_depth(old, gx, gy)


def render(args, verbose=False, meta=None):
    """The terrain image. `meta` (a dict), if given, receives "zones" (placement per zone)
    and "owner" (per-pixel index into zones, -1 = none) for overlays."""
    db = sqlite3.connect(f"file:{CLIENT}/cd_image/rdb.db?mode=ro", uri=True)
    xml = open(args.coords).read()
    zones = []
    for pid, name, ox, xs, oz, zs in re.findall(
            r'id="(\d+)" name="([^"]*)" x="([-\d.]+)" xscale="([\d.]+)" z="([-\d.]+)" zscale="([\d.]+)"', xml):
        if not (0.9 <= float(xs) <= 1.1 and 0.9 <= float(zs) <= 1.1):
            continue  # dungeon insets drawn at other scales (outdoor zones are ~1)
        pid = int(pid)
        grid = db.execute("select data from rdb_1000009 where id=?", (pid,)).fetchone()
        shade = db.execute("select data from rdb_1000007 where id=?", (pid,)).fetchone()
        if not grid or bytes(grid[0])[:4] != b"CHGA" or not shade:
            print(f"skip {pid} {name}: no terrain", file=sys.stderr)
            continue
        w, h = struct.unpack_from("<HH", bytes(grid[0]), 12)
        zones.append((pid, name, float(ox), float(oz), float(xs), float(zs), w, h, bytes(shade[0]), bytes(grid[0])))

    s = args.scale
    width = int((WORLD[1] - WORLD[0]) * s + 0.5)
    height = int((WORLD[2] - WORLD[3]) * s + 0.5)
    canvas = Image.new("RGB" if args.colour else "L", (width, height), 0)
    textures = Textures(db) if args.colour else None
    water = Image.new("L", (width, height), 0)
    pixels = np.asarray(canvas).copy()
    owner_id = np.full((height, width), -1, dtype=np.int16)  # who shows each pixel
    base_owner = np.full((height, width), -1, dtype=np.int16)  # the same, cities left out
    placed = []
    # Big zones first, so cities and small zones sit on top of their surroundings.
    for pid, name, ox, oz, xs, zs, w, h, blob, ground in sorted(zones, key=lambda z: -(z[6] * z[7])):
        maps = shading_maps(blob)
        if args.sun == "avg":
            good = [np.asarray(m, dtype=np.float32) for m in maps[:5] if m is not None]
            img = Image.fromarray(np.clip(np.mean(good, axis=0), 0, 255).astype(np.uint8)) if good else None
        else:
            img = pick(maps, int(args.sun))
        if img is None:
            print(f"skip {pid} {name}: no readable shading map", file=sys.stderr)
            continue
        padded = img.width * 2  # the terrain grid's padded width
        cols, rows = min(img.width, (w + 1) // 2), min(img.height, h)
        img = ImageOps.flip(img.crop((0, 0, cols, rows)))  # north up
        size = (max(1, round(w * CELL * xs * s)), max(1, round(h * CELL * zs * s)))
        img = img.resize(size, Image.LANCZOS)
        left = round((ox - WORLD[0]) * s)
        top = round((WORLD[2] - (oz + h * CELL * zs)) * s)
        if textures:
            ids, idx = tile_indices(ground, padded)
            colour = Image.fromarray(textures.palette(ids)[idx[::-1]]).resize(size, Image.BILINEAR)
            shade = np.asarray(img, dtype=np.float32)
            shade = shade / FLAT_SHADE  # 1.0 = flat, unshadowed ground (same in every zone)
            rgb = np.asarray(colour, dtype=np.float32) * shade[..., None]
            if not args.no_water:
                # Underwater ground is textured "shallows" (lakes sit at any height, so
                # height can't tell water apart).
                wet_index = textures.water_mask(ids)
                wet = wet_index[idx[::-1]]
                hg = heights(ground, padded)
                if hg is not None and hg.dtype == np.uint16:
                    # 16-bit zones (the southern coasts) floor their open sea with ordinary
                    # sand near height 128; land starts around 6000.
                    wet = wet | (hg[::-1] < SEA_U16)
                # Collected map-wide and painted last: zones overlap their neighbours with
                # rough filler terrain that would otherwise hide a river. Cities (small
                # zones, drawn last) replace the water under them with their own.
                city = w * h <= CITY_CELLS
                if wet.any() or city:
                    zone_wet = Image.fromarray((wet * 255).astype(np.uint8)).resize(size, Image.BILINEAR)
                    under = water.crop((left, top, left + size[0], top + size[1]))
                    if city:  # faded in at the edges, like the city's terrain
                        lx = np.arange(size[0], dtype=np.float32)[None, :]
                        ly = np.arange(size[1], dtype=np.float32)[:, None]
                        ramp = max(2.0, 0.15 * min(size))
                        a = np.clip((rect_depth((0, 0) + size, lx, ly) + 1) / ramp, 0, 1)
                        mix = np.asarray(zone_wet, np.float32) * a + np.asarray(under, np.float32) * (1 - a)
                        zone_wet = Image.fromarray(mix.astype(np.uint8))
                    else:
                        zone_wet = ImageChops.lighter(under, zone_wet)
                    water.paste(zone_wet, (left, top))
            img = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8))
        # Zones overlap their neighbours with filler terrain. Each overlap is split straight
        # down its middle (see split_overlap), so borders run in straight lines. Cities go
        # on top, their edges faded into the zone around them.
        cw, ch = img.size
        x0, y0 = max(0, -left), max(0, -top)
        x1, y1 = min(cw, width - left), min(ch, height - top)
        if x1 <= x0 or y1 <= y0:
            continue
        gx = np.arange(left + x0, left + x1, dtype=np.float32)[None, :]
        gy = np.arange(top + y0, top + y1, dtype=np.float32)[:, None]
        rect = (left, top, left + cw, top + ch)
        city = w * h <= CITY_CELLS
        region = (slice(top + y0, top + y1), slice(left + x0, left + x1))
        arr = np.asarray(img)[y0:y1, x0:x1]
        target = pixels[region]
        index = len(placed)
        if city:
            ramp = max(2.0, 0.15 * min(cw, ch))
            alpha = np.clip((rect_depth(rect, gx, gy) + 1) / ramp, 0, 1)
            a = alpha[..., None] if arr.ndim == 3 else alpha
            target[...] = (arr * a + target * (1 - a)).astype(np.uint8)
            owner_id[region] = np.where(alpha > 0.5, index, owner_id[region])
        else:
            base = base_owner[region]
            take = base < 0
            for j in np.unique(base):
                if j >= 0:
                    take |= (base == j) & split_overlap(rect, placed[j]["rect"], gx, gy)
            base_owner[region] = np.where(take, index, base)
            owner_id[region] = np.where(take, index, owner_id[region])
            target[take] = arr[take]
        placed.append(dict(pid=pid, name=name, ox=ox, oz=oz, xs=xs, zs=zs, w=w, h=h,
                           left=left, top=top, size=(cw, ch), rect=rect, city=city))
        if verbose:
            print(f"{pid:5} {name:28} {w}x{h} -> {size} at {left},{top}")
    canvas = Image.fromarray(pixels)
    if meta is not None:
        meta.update(zones=placed, owner=owner_id, base_owner=base_owner, scale=s, size=(width, height))
    if textures and not args.no_water:
        rgb = np.asarray(canvas, dtype=np.float32)
        wet = np.asarray(water, dtype=np.float32)[..., None] / 255.0
        light = rgb.mean(axis=2, keepdims=True) / max(1.0, float(rgb.mean()))
        tint = np.array(WATER, dtype=np.float32) * (0.8 + 0.2 * np.clip(light, 0.5, 1.5))
        canvas = Image.fromarray(np.clip(rgb * (1 - wet) + tint * wet, 0, 255).astype(np.uint8))
    return canvas


if __name__ == "__main__":
    sys.exit(main())
