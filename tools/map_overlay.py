#!/usr/bin/env python3
"""Map overlays drawn from game data, for tools/map_terrain.py renders.

  zone borders  between the zones each pixel was given to (map_terrain's ownership,
                cities left out: they fade into their zone)
  zone names    at the middle of each zone's own area
  whompahs      stands + arcs between linked stands, from the statels in rdb_1000026
                (link marker 00 01 86 a1, then BE <u16 index><u16 destination playfield>)
  places        the game's area names (rdb_1000014: f32 x, y, z, u16 length, name)
  grid, shops   statels by template name ("Enter The Grid") or class (51035 vendors)
  legend        top-left corner, open sea

Sizes scale with the level (factor = pixels per metre / Saavick's 0.19).
"""
import collections
import os
import re
import sqlite3
import struct

import numpy as np
from PIL import Image, ImageDraw, ImageFont

import map_terrain

FONTS = os.path.join(map_terrain.CLIENT, "fonts")
BORDER = (235, 240, 245, 150)
ZONE_TEXT = (255, 255, 255, 255)
PLACE_TEXT = (232, 236, 241, 255)
OUTLINE = (10, 13, 18, 230)
# Whompah factions, as Saavick's Map colours them (the statels carry no faction we could
# find): keyed by (playfield, sorted destination playfields), since a zone can have two
# stands of different sides (The Longest Road, Broken Shores, Omni-1 Entertainment).
WHOMPAH_FACTION = {
    (505, (551, 795)): "clan",  # Avalon
    (540, (551, 640, 795)): "clan",  # Old Athen
    (551, (505, 540, 600)): "clan",  # Wailing Wastes
    (560, (565, 790)): "neutral",  # Mort
    (565, (560, 566)): "neutral",  # Newland Desert
    (566, (565, 655, 800)): "neutral",  # Newland City
    (600, (551, 605, 640)): "neutral",  # Varmint Woods
    (605, (600, 665)): "clan",  # Belial Forest
    (610, (630, 635, 685)): "omni",  # Southern Artery Valley
    (630, (610, 705, 760)): "neutral",  # Pleasant Meadows
    (635, (610, 760, 795)): "omni",  # Stret East Bank GOLD
    (640, (540, 600, 655)): "clan",  # Tir
    (655, (566, 640, 710)): "neutral",  # Andromeda
    (665, (605, 795)): "clan",  # Broken Shores
    (665, (730, 760)): "omni",  # Broken Shores
    (685, (610, 710, 730)): "omni",  # Galway County
    (696, (705,)): "omni",  # Mutant Domain
    (705, (630,)): "omni",  # Omni1 Entertainment
    (705, (696, 710, 730)): "omni",  # Omni1 Entertainment
    (710, (655, 685, 705)): "omni",  # Omni-1 Trade
    (730, (665, 685, 705)): "omni",  # Rome Park
    (760, (630, 635, 665)): "clan",  # 4 Holes
    (790, (560, 800)): "neutral",  # Stret West Bank
    (795, (635,)): "omni",  # The Longest Road
    (795, (505, 540, 665)): "clan",  # The Longest Road
    (800, (566, 790)): "neutral",  # Borealis
}
FACTION_COLOUR = {"omni": (54, 162, 253, 255), "clan": (255, 138, 0, 255), "neutral": (1, 172, 1, 255)}
ARC_ALPHA = 215
ARC_OUTLINE = (10, 13, 18, 150)

# Area name categories (from the name; the data doesn't tag them), first match wins.
CATEGORIES = (
    ("land", re.compile(r"land ?control", re.I), (143, 207, 154, 255)),
    ("settlement", re.compile(r"\b(city|town|village|outpost|base|fort|hq|station|post|haven|academy|camp|"
                              r"headquarters|settlement|farm|shack|hut|bunker|tower|garrison|depot)s?\b", re.I),
     (240, 160, 80, 255)),
    ("danger", re.compile(r"\b(lair|hive|pit|den|nest|dungeon|crypt|cave|caves|spawn|breeding|hellpit|"
                          r"slaughter|feeding|monsterlair)\b", re.I), (255, 122, 112, 255)),
    ("water", re.compile(r"\b(river|lake|beach|shallows|falls|bay|coast|delta|marsh|swamp|pond|shore|"
                         r"lagoon|bank|cove|harbou?r|dam)\b", re.I), (176, 222, 255, 255)),
)
# Names that only say where they are relative to something else ("West of X", "Area
# Around X"): hidden on every level.
RELATIVE = re.compile(r"\b(north|south|east|west|north-?east|north-?west|south-?east|south-?west|"
                      r"ne|nw|se|sw)\s*(-\s*)?of\b|\baround\b", re.I)


def category_colour(name):
    for _, pattern, colour in CATEGORIES:
        if pattern.search(name):
            return colour
    return PLACE_TEXT
# Area names the developers left in (test names, lower-case scratch labels).
JUNK = re.compile(r"^(?i:default|test)|sasas|^[a-z]|(?i:no.?spawn|map border|shouldn.?t be here|^empty district)")
# Zones in coords.xml that aren't travel destinations of their own (an unused copy of the
# Coast of Peace, a two-name test area); arenas are skipped by name.
UNNAMED = {656, 586}


def font(size, bold=True):
    name = "liberation-sans-bold.ttf" if bold else "liberation-sans-regular.ttf"
    try:
        return ImageFont.truetype(os.path.join(FONTS, name), max(6, int(size)))
    except OSError:
        return ImageFont.load_default()


def db():
    return sqlite3.connect(f"file:{map_terrain.CLIENT}/cd_image/rdb.db?mode=ro", uri=True)


def whompah_links(con, zones):
    """[(playfield, local x, local z, destination playfield)] between the given zones."""
    known = {z["pid"] for z in zones}
    links = []
    for pid, blob in con.execute("select id, data from rdb_1000026"):
        if pid not in known:
            continue
        d = bytes(blob)
        own = struct.pack("<H", pid)
        for m in re.finditer(rb"\x00\x01\x86\xa1", d):
            j = m.start()
            _, dest = struct.unpack_from(">HH", d, j + 4)
            if dest not in known or dest == pid:
                continue
            lo = max(0, j - 400)
            headers = list(re.finditer(rb"..\x00\x00" + re.escape(own) + rb".\xc0", d[lo:j], re.S))
            if not headers:
                continue
            hdr = lo + headers[-1].start()
            p = d.find(struct.pack("<I", pid), hdr + 8, hdr + 40)
            if p < 0:
                continue
            x, _, z = struct.unpack_from("<fff", d, p + 4)
            links.append((pid, x, z, dest))
    return links


def template_name(con, template, cache={}):
    """An item record's name (rdb_1000020: ... 15 00 00 00 21 00 00 00, u16 name length,
    u16 description length, name)."""
    if template not in cache:
        row = con.execute("select data from rdb_1000020 where id=?", (template,)).fetchone()
        name = ""
        if row:
            d = bytes(row[0])
            k = d.find(b"\x15\x00\x00\x00\x21\x00\x00\x00")
            if k >= 0:
                n = struct.unpack_from("<H", d, k + 8)[0]
                name = d[k + 12:k + 12 + n].decode("latin-1")
        cache[template] = name
    return cache[template]


def statels(con, zones):
    """[(playfield, statel class, template name, local x, local z)]: each statel's header
    (u16 class, 00 00, u16 playfield, u16 instance | 0xc000), then the playfield as a u32,
    position x y z, five more floats and the template item's id."""
    known = {z["pid"] for z in zones}
    out = []
    for pid, blob in con.execute("select id, data from rdb_1000026"):
        if pid not in known:
            continue
        d = bytes(blob)
        own = struct.pack("<H", pid)
        for m in re.finditer(rb"(..)\x00\x00" + re.escape(own) + rb".\xc0", d, re.S):
            p = d.find(struct.pack("<I", pid), m.start() + 8, m.start() + 40)
            if p < 0 or p + 40 > len(d):
                continue
            x, _, z = struct.unpack_from("<fff", d, p + 4)
            kind = struct.unpack("<H", m.group(1))[0]
            out.append((pid, kind, template_name(con, struct.unpack_from("<I", d, p + 36)[0]), x, z))
    return out


SHOP_CLASS = 51035  # vendor terminals
GRID_ENTRY = "Enter The Grid"
GRID_COLOUR = (80, 226, 236, 255)
SHOP_COLOUR = (250, 214, 92, 255)
SHOP_CLUSTER = 150  # metres: a city's row of shop terminals is one mark


def markers(con, zones):
    """Grid entrances, and shops grouped by place: [(kind, zone, x, z)]."""
    by_pid = {z["pid"]: z for z in zones}
    grids, shops = [], []
    for pid, kind, name, x, z in statels(con, zones):
        if pid in UNNAMED:
            continue
        if name == GRID_ENTRY:
            grids.append((pid, x, z))
        elif kind == SHOP_CLASS:
            for group in shops:
                if group[0] == pid and abs(group[1] - x) < SHOP_CLUSTER and abs(group[2] - z) < SHOP_CLUSTER:
                    group[3].append((x, z))
                    break
            else:
                shops.append((pid, x, z, [(x, z)]))
    out = []
    for pid, x, z in grids:
        if not any(k == "grid" and o["pid"] == pid and abs(ox - x) < 30 and abs(oz - z) < 30 for k, o, ox, oz in out):
            out.append(("grid", by_pid[pid], x, z))
    for pid, _, _, points in shops:
        out.append(("shop", by_pid[pid], sum(p[0] for p in points) / len(points), sum(p[1] for p in points) / len(points)))
    return out


def grid_mark(d, x, y, r):
    d.polygon([(x, y - r - 2), (x + r + 2, y), (x, y + r + 2), (x - r - 2, y)], fill=OUTLINE)
    d.polygon([(x, y - r), (x + r, y), (x, y + r), (x - r, y)], fill=GRID_COLOUR)


def shop_mark(d, x, y, r):
    d.rectangle((x - r - 1, y - r - 1, x + r + 1, y + r + 1), fill=OUTLINE)
    d.rectangle((x - r, y - r, x + r, y + r), fill=SHOP_COLOUR)


def whompah_mark(d, x, y, r, colour):
    """Saavick's whompah mark: a square ring with a dot, in the faction's colour."""
    d.rectangle((x - r - 2, y - r - 2, x + r + 2, y + r + 2), fill=OUTLINE)
    d.rectangle((x - r, y - r, x + r, y + r), outline=colour, width=max(2, r // 2))
    d.rectangle((x - 1, y - 1, x + 1, y + 1), fill=colour)


def places(con, zone):
    row = con.execute("select data from rdb_1000014 where id=?", (zone["pid"],)).fetchone()
    if not row:
        return []
    d = bytes(row[0])
    out, seen = [], set()
    for m in re.finditer(rb"(?=([\x04-\x40])\x00([A-Za-z][\x20-\x7e]{3,63}))", d):
        n, raw, i = m.group(1)[0], m.group(2), m.start()
        if len(raw) < n or i < 12:
            continue
        name = raw[:n].decode("ascii", "replace").strip()
        if (not re.match(r"^[A-Za-z0-9' .,()&-]+$", name) or JUNK.search(name) or RELATIVE.search(name)
                or name in seen):
            continue
        x, y, z = struct.unpack_from("<3f", d, i - 12)
        if 0 <= x <= zone["w"] * 4 and 0 <= z <= zone["h"] * 4 and -500 < y < 2000:
            seen.add(name)
            out.append((name, x, z))
    return out


IMPORTANT = re.compile(r"dynacamp|city|town|outpost|base|fort|camp|hq|village|station|tower|ruins|crater", re.I)


CAMP = re.compile(r"^dynacamp\s*\d*\D*?(\d+)\s*-\s*(\d+)", re.I)
CAMP_COLOUR = (196, 150, 255, 255)


def draw_width(draw, label, fnt):
    box = draw.textbbox((0, 0), label, font=fnt)
    return box[2] - box[0]


def priority(name):
    """Lower draws first: dynacamps, then settlements and landmarks, then the rest."""
    if name.lower().startswith("dynacamp"):
        return 0
    return 1 if IMPORTANT.search(name) else 2


def faction(pid, stand):
    return WHOMPAH_FACTION.get((pid, tuple(sorted(stand["dests"]))), "neutral")


def to_pixel(zone, x, z, scale):
    gx = zone["ox"] + x * zone["xs"]
    gz = zone["oz"] + z * zone["zs"]
    return (gx - map_terrain.WORLD[0]) * scale, (map_terrain.WORLD[2] - gz) * scale


TRACKING = 1  # extra pixels between letters: small bold outlined text otherwise runs together


def text(draw, xy, label, fnt, fill, taken, stroke, tracking=TRACKING, dry=False):
    """Centred, letter-spaced text with an outline; skipped if it would overlap an earlier
    label. All outlines are drawn before any fill, so one letter's outline never covers the
    next letter."""
    advances = [fnt.getlength(c) + tracking for c in label]
    width = sum(advances) - tracking
    ascent, descent = fnt.getmetrics()
    x0 = round(xy[0] - width / 2)
    base = round(xy[1] + (ascent - descent) / 2)  # baseline that centres the text on xy
    box = (x0 - stroke, base - ascent - stroke, x0 + round(width) + stroke, base + descent + stroke)
    pad = 2
    for b in taken:
        if not (box[2] + pad < b[0] or box[0] - pad > b[2] or box[3] + pad < b[1] or box[1] - pad > b[3]):
            return False
    if dry:
        return box
    xs, x = [], float(x0)
    for adv in advances:
        xs.append(round(x))
        x += adv
    if stroke:
        for c, cx in zip(label, xs):
            draw.text((cx, base), c, font=fnt, fill=OUTLINE, anchor="ls", stroke_width=stroke, stroke_fill=OUTLINE)
    for c, cx in zip(label, xs):
        draw.text((cx, base), c, font=fnt, fill=fill, anchor="ls")
    taken.append(box)
    return True


def arc_points(a, b, bend=0.34, steps=32):
    (x0, y0), (x1, y1) = a, b
    mx, my = (x0 + x1) / 2, (y0 + y1) / 2
    dx, dy = x1 - x0, y1 - y0
    cx, cy = mx - dy * bend, my + dx * bend  # control point off to one side
    pts = []
    for k in range(steps + 1):
        t = k / steps
        pts.append(((1 - t) ** 2 * x0 + 2 * (1 - t) * t * cx + t * t * x1,
                    (1 - t) ** 2 * y0 + 2 * (1 - t) * t * cy + t * t * y1))
    return pts


def legend(d, factor, stand, mark):
    """Key in the top-left corner (open sea, outside every zone)."""
    detailed = factor >= 1
    fnt = font(10) if not detailed else font(round(12 * factor ** 0.6))
    ascent, descent = fnt.getmetrics()
    row = ascent + descent + max(4, round(5 * factor ** 0.6))
    icon = max(2 * stand + 6, 3 * row // 2)  # icon column width
    rows = [("whompah", FACTION_COLOUR["omni"], "Omni whompah"),
            ("whompah", FACTION_COLOUR["clan"], "Clan whompah"),
            ("whompah", FACTION_COLOUR["neutral"], "Neutral whompah"),
            ("line", (225, 230, 236, 255), "Mixed route"),
            ("grid", None, "Grid entrance")]
    if detailed:
        rows += [("shop", None, "Shops"),
                 ("camp", None, "Dynacamp (top level)")]
        names = {"land": "Land control", "settlement": "Settlement", "danger": "Danger", "water": "Water"}
        rows += [("text", colour, names[kind]) for kind, _, colour in CATEGORIES]
    rows += [("border", None, "Zone border")]
    pad = max(6, round(8 * factor ** 0.6))
    width = icon + max(sum(fnt.getlength(c) + TRACKING for c in label) for _, _, label in rows) + 2 * pad
    height = len(rows) * row + 2 * pad
    x0 = y0 = pad
    d.rectangle((x0, y0, x0 + width, y0 + height), fill=(13, 16, 21, 225), outline=(70, 78, 90, 255))
    for k, (kind, colour, label) in enumerate(rows):
        cy = y0 + pad + k * row + row // 2
        cx = x0 + pad + icon // 2 - 2
        if kind == "whompah":
            whompah_mark(d, cx, cy, stand, colour)
        elif kind == "line":
            d.line((cx - icon // 2 + 2, cy, cx + icon // 2 - 2, cy), fill=colour[:3] + (ARC_ALPHA,), width=max(2, round(2.5 * factor ** 0.7)))
        elif kind == "grid":
            grid_mark(d, cx, cy, mark)
        elif kind == "shop":
            shop_mark(d, cx, cy, mark)
        elif kind == "camp":
            r = max(1.5, 1.5 * factor) + 0.5
            d.ellipse((cx - r - 1.5, cy - r - 1.5, cx + r + 1.5, cy + r + 1.5), fill=OUTLINE)
            d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=CAMP_COLOUR)
        elif kind == "text":
            text(d, (cx, cy), "Aa", fnt, colour, [], 1)
        elif kind == "border":
            d.line((cx - icon // 2 + 2, cy, cx + icon // 2 - 2, cy), fill=BORDER, width=max(1, round(factor)))
        label_width = sum(fnt.getlength(c) + TRACKING for c in label) - TRACKING
        text(d, (x0 + pad + icon + label_width / 2, cy), label, fnt,
             ZONE_TEXT if kind != "text" else colour, [], 1)


def draw(canvas, meta, factor, whompahs_only=False):
    """Draw the overlays onto `canvas` (the render that filled `meta`). `whompahs_only`: just
    the whompah arcs and stands, thin (the smallest level, too small for anything else)."""
    con = db()
    zones, owner, scale = meta["zones"], meta["owner"], meta["scale"]
    base = meta.get("base_owner", owner)  # borders: cities fade into their zone, no box round them
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    d.fontmode = "1"  # hard-edged text: anti-aliased edges smear when the client scales the map
    taken = []

    # Borders: where the owning zone changes.
    if not whompahs_only:
        edge = np.zeros(base.shape, dtype=bool)
        edge[:, 1:] |= (base[:, 1:] != base[:, :-1]) & (base[:, 1:] >= 0) & (base[:, :-1] >= 0)
        edge[1:, :] |= (base[1:, :] != base[:-1, :]) & (base[1:, :] >= 0) & (base[:-1, :] >= 0)
        if factor >= 1.5:
            grown = edge.copy()
            grown[:, 1:] |= edge[:, :-1]
            grown[1:, :] |= edge[:-1, :]
            edge = grown
        lines = np.zeros(owner.shape + (4,), dtype=np.uint8)
        lines[edge] = BORDER
        layer.alpha_composite(Image.fromarray(lines, "RGBA"))

    # Whompah arcs and stands.
    stands = collections.OrderedDict()  # (pid, rounded x, z) -> pixel, destinations
    by_pid = {z["pid"]: z for z in zones}
    for pid, x, z, dest in whompah_links(con, zones):
        key = next((k for k in stands if k[0] == pid and abs(k[1] - x) < 80 and abs(k[2] - z) < 80), None)
        if key is None:
            key = (pid, x, z)
            stands[key] = {"xy": to_pixel(by_pid[pid], x, z, scale), "dests": set()}
        stands[key]["dests"].add(dest)
    drawn = set()
    for key, stand in stands.items():
        for dest in stand["dests"]:
            pair = tuple(sorted((key[0], dest)))
            if pair in drawn:
                continue
            others = [s for k, s in stands.items() if k[0] == dest and key[0] in s["dests"]]
            if not others:
                continue
            other = min(others, key=lambda s: (s["xy"][0] - stand["xy"][0]) ** 2 + (s["xy"][1] - stand["xy"][1]) ** 2)
            drawn.add(pair)
            a, b = faction(key[0], stand), faction(dest, other)
            colour = FACTION_COLOUR[a] if a == b else (225, 230, 236, 255)
            pts = arc_points(stand["xy"], other["xy"])
            wdt = 1 if whompahs_only else max(2, round(2.5 * factor ** 0.7))
            d.line(pts, fill=ARC_OUTLINE, width=wdt + 2, joint="curve")
            d.line(pts, fill=colour[:3] + (ARC_ALPHA,), width=wdt, joint="curve")
    stand_r = r = 2 if whompahs_only else max(3, round(4 * factor ** 0.7))
    for key, stand in stands.items():
        x, y = round(stand["xy"][0]), round(stand["xy"][1])
        whompah_mark(d, x, y, r, FACTION_COLOUR[faction(key[0], stand)])
        taken.append((x - r - 2, y - r - 2, x + r + 2, y + r + 2))
    if whompahs_only:
        return composite(canvas, layer)

    # Grid entrances everywhere, shops on the detailed levels.
    mark = max(3, round(3.5 * factor ** 0.7))
    for kind, zone, x, z in markers(con, zones):
        if kind == "shop" and factor < 1:
            continue
        px, py = (round(v) for v in to_pixel(zone, x, z, scale))
        (grid_mark if kind == "grid" else shop_mark)(d, px, py, mark)
        taken.append((px - mark - 2, py - mark - 2, px + mark + 2, py + mark + 2))

    # Zone names, then places (places only on the detailed levels).
    overview = factor < 1
    zone_font = font(10) if overview else font(round(14 * factor ** 0.6))
    line = zone_font.getmetrics()[0] + zone_font.getmetrics()[1]
    # Small zones first (they have the least room), and on the overview every zone gets a
    # name (useful for whompah travel): if the middle is taken, try nudging it, then two lines.
    order = sorted(range(len(zones)), key=lambda i: zones[i]["w"] * zones[i]["h"])
    for i in order:
        zone = zones[i]
        if zone["pid"] in UNNAMED or "arena" in zone["name"].lower():
            continue
        ys, xs = np.nonzero(owner == i)
        if xs.size:
            cx, cy = float(np.median(xs)), float(np.median(ys))
        else:  # wholly covered by its neighbours (Tir County, Newland, ...): its rectangle's middle
            zl, zt, zr, zb = zone["rect"]
            cx, cy = (zl + zr) / 2, (zt + zb) / 2
        name = zone["name"].strip()
        label = name if overview else name.upper()
        words = label.split()
        split = None
        if len(words) > 1:
            k = min(range(1, len(words)), key=lambda k: abs(len(" ".join(words[:k])) - len(" ".join(words[k:]))))
            split = [" ".join(words[:k]), " ".join(words[k:])]
        tries = [(0, 0)]
        for step in (1, 2, 3):  # rings of nudges, nearest first
            tries += [(0, -step * line), (0, step * line), (-2 * step * line, 0), (2 * step * line, 0),
                      (-2 * step * line, -step * line), (2 * step * line, -step * line),
                      (-2 * step * line, step * line), (2 * step * line, step * line)]
        stroke = max(1, round(factor)) if not overview else 1
        placed = False
        for dx, dy in tries:
            if text(d, (cx + dx, cy + dy), label, zone_font, ZONE_TEXT, taken, stroke):
                placed = True
                break
        if not placed and split:
            for dx, dy in tries:
                top, bottom = (cx + dx, cy + dy - line / 2), (cx + dx, cy + dy + line / 2)
                a = text(d, top, split[0], zone_font, ZONE_TEXT, taken, stroke, dry=True)
                b = a and text(d, bottom, split[1], zone_font, ZONE_TEXT, taken + [a], stroke, dry=True)
                if a and b:
                    text(d, top, split[0], zone_font, ZONE_TEXT, taken, stroke)
                    text(d, bottom, split[1], zone_font, ZONE_TEXT, taken, stroke)
                    placed = True
                    break
        if not placed and overview:
            # Every zone is named on the overview: where it covers the least.
            def cover(offset):
                box = text(d, (cx + offset[0], cy + offset[1]), label, zone_font, ZONE_TEXT, [], stroke, dry=True)
                return sum(max(0, min(box[2], b[2]) - max(box[0], b[0])) * max(0, min(box[3], b[3]) - max(box[1], b[1]))
                           for b in taken)
            dx, dy = min(tries[:9], key=cover)
            text(d, (cx + dx, cy + dy), label, zone_font, ZONE_TEXT, [], stroke)
            taken.append(text(d, (cx + dx, cy + dy), label, zone_font, ZONE_TEXT, [], stroke, dry=True))
    if factor >= 1:
        # Readable on the 1x level (11 px) and not oversized on HD; important names first,
        # so they win when labels would overlap.
        place_font = font(round(12 * factor ** 0.6))
        dot = max(1.5, 1.5 * factor)
        visible = {zones[i]["pid"] for i in np.unique(owner) if i >= 0}
        candidates = [(zone, name, x, z) for zone in zones if zone["pid"] not in UNNAMED
                      for name, x, z in places(con, zone)]
        candidates.sort(key=lambda c: priority(c[1]))
        camp_font = font(round(12 * factor ** 0.6))
        for zone, name, x, z in candidates:
            px, py = to_pixel(zone, x, z, scale)
            if not (0 <= px < canvas.width and 0 <= py < canvas.height):
                continue
            here = owner[int(py), int(px)]
            if here < 0 or (zones[here]["pid"] != zone["pid"] and zone["pid"] in visible):
                continue  # this zone's filler, shown by its neighbour
            camp = CAMP.match(name)
            if name.lower().startswith("dynacamp"):
                # Saavick style: a purple dot and one number, the top of the camp's level
                # range (the data has no separate boss level).
                if not camp:
                    continue  # "Dynacamp Template" and other unnamed spawners
                label = camp.group(2)
                lx = px + dot + 4 + 0.5 * (draw_width(d, label, camp_font) + TRACKING * (len(label) - 1))
                if text(d, (lx, py), label, camp_font, CAMP_COLOUR, taken, max(2, round(factor * 1.5))):
                    r = dot + 0.5
                    d.ellipse((px - r - 1.5, py - r - 1.5, px + r + 1.5, py + r + 1.5), fill=OUTLINE)
                    d.ellipse((px - r, py - r, px + r, py + r), fill=CAMP_COLOUR)
                continue
            if text(d, (px, py - 6 * factor), name, place_font, category_colour(name), taken, max(1, round(factor * 0.8))):
                d.ellipse((px - dot, py - dot, px + dot, py + dot), fill=PLACE_TEXT, outline=OUTLINE)

    legend(d, factor, stand_r, mark)
    return composite(canvas, layer)


def composite(canvas, layer):
    out = canvas.convert("RGBA")
    out.alpha_composite(layer)
    return out.convert("RGB")
