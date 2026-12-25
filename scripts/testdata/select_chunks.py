#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Keeps the most varied candidates of each source: test_data/selection.json and contact sheets."""
import argparse
import sys

import numpy as np
from PIL import Image, ImageDraw

from secamlib.common import CANDIDATES, DATA, read_json, write_json

FEATURES = ["brightness", "saturation", "chroma_noise"]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--keep", type=int, default=6)
args = parser.parse_args()


def choose(points: np.ndarray, keep: int) -> list[int]:
    """Starts at the most typical candidate, then adds the farthest from those chosen."""
    spread = points.std(axis=0)
    z = (points - points.mean(axis=0)) / np.where(spread > 0, spread, 1)
    chosen = [int(np.linalg.norm(z, axis=1).argmin())]
    while len(chosen) < min(keep, len(z)):
        distance = np.linalg.norm(z[:, None] - z[chosen][None], axis=2).min(axis=1)
        distance[chosen] = -1
        chosen.append(int(distance.argmax()))
    return sorted(chosen)


def sheet(source: str, found: dict[int, dict], kept: list[int]) -> None:
    image = Image.new("RGB", (5 * 190, 4 * 170), "black")
    draw = ImageDraw.Draw(image)
    for i, feature in found.items():
        x, y = i % 5 * 190 + 5, i // 5 * 170 + 5
        thumb = CANDIDATES / source / f"c{i:02}" / "thumb.png"
        if i in kept:
            draw.rectangle((x - 4, y - 4, x + 183, y + 147), fill=(0, 220, 0))
        if thumb.exists():
            image.paste(Image.open(thumb).resize((180, 144)), (x, y))
        text = "/".join(f"{feature[k]:.3g}" for k in FEATURES) if FEATURES[0] in feature else feature["reason"][:28]
        draw.text((x, y + 149), f"{i}: {text}", fill="white")
    image.save(DATA / f"selection-{source}.png")


selection = {}
for folder in sorted(p for p in CANDIDATES.iterdir() if p.is_dir()):
    found = {int(p.parent.name[1:]): read_json(p) for p in sorted(folder.glob("c*/features.json"))}
    ok = [i for i, feature in found.items() if feature["ok"]]
    if len(ok) < min(args.keep, len(found)):        # a short recording of your own has a single candidate
        print(f"{folder.name}: only {len(ok)} usable candidates", file=sys.stderr)
    kept = [ok[i] for i in choose(np.array([[found[i][k] for k in FEATURES] for i in ok]), args.keep)] if ok else []
    selection[folder.name] = {"indices": kept, "features": {str(i): found[i] for i in ok}}
    sheet(folder.name, found, kept)
    print(folder.name, kept)
write_json(DATA / "selection.json", selection)
