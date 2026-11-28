#!/usr/bin/env python3
"""Build a high-resolution copy of an installed planet map pack (e.g. Saavick's Map).

The pack's largest zoom levels are stitched from their 128px PNG tiles, upscaled with
Real-ESRGAN (realesrgan-ncnn-vulkan, model realesr-animevideov3: keeps the pixel-font labels
crisp and lines clean) and added as new zoom levels. The original .bin is kept byte for
byte; the new tiles are appended after it, so every original level still works.

Usage (client closed or not; the client reads packs at map open):
  tools/map_hd.py [--src DIR] [--dst DIR] [--scale 2] [--edits edits.py]
Defaults: src = <client>/cd_image/textures/PlanetMap/SaavicksMap, dst = ...SaavicksMapHD.

--edits names a Python file defining edit(image, level_index, size) -> image, applied to
each source level at its original resolution before upscaling (for map corrections).

Only the script lives in this repo: the map art belongs to its author and stays local.
"""
import argparse
import hashlib
import io
import os
import shutil
import subprocess
import sys
import tempfile

from PIL import Image

Image.MAX_IMAGE_PIXELS = None  # our own stitched maps are large on purpose

CLIENT = os.environ.get("SPIRITECH_CLIENT", os.path.expanduser("~/Games/spiritech/client"))
MAPS = os.path.join(CLIENT, "cd_image", "textures", "PlanetMap")


def parse(txt_path):
    head, levels, cur = [], [], None
    for line in open(txt_path, encoding="latin-1").read().splitlines():
        parts = line.split(None, 1)
        key = parts[0] if parts else ""
        if key == "File":
            cur = {"file": parts[1], "pos": []}
            levels.append(cur)
        elif cur is None:
            head.append(line)
        elif key == "TextureSize":
            cur["tex"] = int(parts[1])
        elif key == "Size":
            cur["size"] = tuple(map(int, parts[1].split()))
        elif key == "Tiles":
            cur["tiles"] = tuple(map(int, parts[1].split()))
        elif key == "MapRect":
            cur["rect"] = tuple(map(int, parts[1].split()))
        elif key == "FilePos":
            cur["pos"].append(int(parts[1]))
    return head, levels


def stitch(data, level):
    """Tiles are stored column by column."""
    tx, ty = level["tiles"]
    t = level["tex"]
    img = Image.new("RGB", (tx * t, ty * t))
    for i, start in enumerate(level["pos"]):
        tile = Image.open(io.BytesIO(data[start:start + 4_000_000])).convert("RGB")
        img.paste(tile, ((i // ty) * t, (i % ty) * t))
    return img


def upscale(img, scale, work):
    src, dst = os.path.join(work, "in.png"), os.path.join(work, "out.png")
    img.save(src)
    subprocess.run(["realesrgan-ncnn-vulkan", "-i", src, "-o", dst, "-n", "realesr-animevideov3",
                    "-s", str(scale)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return Image.open(dst).convert("RGB")


def tiles_of(img, tex):
    """PNG bytes per tile, column by column, padded to whole tiles."""
    tx, ty = -(-img.width // tex), -(-img.height // tex)
    canvas = Image.new("RGB", (tx * tex, ty * tex))
    canvas.paste(img, (0, 0))
    out = []
    for x in range(tx):
        for y in range(ty):
            buf = io.BytesIO()
            canvas.crop((x * tex, y * tex, (x + 1) * tex, (y + 1) * tex)).save(buf, "PNG", optimize=True)
            out.append(buf.getvalue())
    return (tx, ty), out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default=os.path.join(MAPS, "SaavicksMap"))
    ap.add_argument("--dst", default=os.path.join(MAPS, "SaavicksMapHD"))
    ap.add_argument("--scale", type=int, default=2, choices=(2, 3, 4))
    ap.add_argument("--edits")
    args = ap.parse_args()

    src_name = os.path.basename(args.src.rstrip("/"))
    dst_name = os.path.basename(args.dst.rstrip("/"))
    txt = [f for f in os.listdir(args.src) if f.lower().endswith(".txt") and f.lower() != "readme.txt"][0]
    head, levels = parse(os.path.join(args.src, txt))
    bin_name = os.path.basename(levels[0]["file"])
    data = open(os.path.join(args.src, bin_name), "rb").read()

    edit = None
    if args.edits:
        scope = {}
        exec(compile(open(args.edits).read(), args.edits, "exec"), scope)
        edit = scope["edit"]

    largest = max(l["size"][0] * l["size"][1] for l in levels)
    out = bytearray(data)
    stored = {}  # tile hash -> position (blank tiles repeat)
    new_levels = []
    with tempfile.TemporaryDirectory() as work:
        for index, level in enumerate(levels):
            new_levels.append(dict(level, origin=index))
            if level["size"][0] * level["size"][1] != largest:
                continue
            print(f"level {index}: {level['size']} -> x{args.scale}", flush=True)
            img = stitch(data, level).crop((0, 0) + level["size"])
            if edit:
                img = edit(img, index, level["size"])
            big = upscale(img, args.scale, work)
            (tx, ty), pngs = tiles_of(big, level["tex"])
            positions = []
            for png in pngs:
                key = hashlib.sha1(png).digest()
                if key not in stored:
                    stored[key] = len(out)
                    out += png
                positions.append(stored[key])
            s = args.scale
            new_levels.append({
                "tex": level["tex"], "size": (big.width, big.height), "tiles": (tx, ty),
                "rect": tuple(v * s for v in level["rect"]), "pos": positions, "origin": index,
            })

    os.makedirs(args.dst, exist_ok=True)
    out_bin = bin_name.replace(".bin", "hd.bin") if src_name != dst_name else bin_name
    open(os.path.join(args.dst, out_bin), "wb").write(out)
    lines = []
    for line in head:
        if line.startswith("Name "):
            line = line.rstrip().rstrip('"') + ' (HD)"'
        lines.append(line.replace(src_name + "/", dst_name + "/"))
    for level in new_levels:
        lines += ["", f"File {dst_name}/{out_bin}", f"TextureSize {level['tex']}", "",
                  "Size %d %d" % level["size"], "Tiles %d %d" % level["tiles"],
                  "MapRect %d %d %d %d" % level["rect"]]
        lines += [f"FilePos {p}" for p in level["pos"]]
    open(os.path.join(args.dst, out_bin.replace(".bin", ".txt")), "w", encoding="latin-1").write("\n".join(lines) + "\n")
    for extra in os.listdir(args.src):
        if extra.lower().endswith((".xml", "readme.txt")):
            shutil.copy(os.path.join(args.src, extra), os.path.join(args.dst, extra))
    print(f"wrote {args.dst} ({len(out) / 1e6:.0f} MB, {len(new_levels)} levels)")


if __name__ == "__main__":
    sys.exit(main())
