#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Measures brightness, saturation and chroma noise of every candidate."""
import argparse
import shutil

import numpy as np
from PIL import Image
from scipy.ndimage import uniform_filter1d

from secamlib import snapshots
from secamlib.common import CANDIDATES, read_json, write_json

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--sources", nargs="+", help="folders of test_data/candidates")
args = parser.parse_args()


def measure(folder) -> dict:
    snap = folder / "snap"
    shutil.rmtree(snap, ignore_errors=True)
    snapshots.snapshot(folder / "video.yuv", snap, 10, 40, ["repair", "output"])
    brightness, saturation, noise, spread = [], [], [], []
    for frame in snapshots.frames(snap):
        stages = snapshots.load(frame)
        picture = stages["output"]["frame"][40:536].astype(float)
        y, cb, cr = picture[:, 0::2][:, 40:680], picture[:, 1::4][:, 20:340], picture[:, 3::4][:, 20:340]
        brightness.append(y.mean())
        spread.append(y.std())
        saturation.append(np.hypot(cb - 128, cr - 128).mean())
        if "repair" in stages:          # absent on plain screens
            clean = stages["repair"]["clean"][20:256, 20:340].astype(float)
            grain = clean - uniform_filter1d(clean, 15, axis=1)
            noise.append(np.median(np.abs(grain[2:] - grain[:-2])) / (0.6745 * np.sqrt(2)))
    Image.open(snap / "frame-000025/80-output/preview.png").resize((360, 288)).save(folder / "thumb.png")
    shutil.rmtree(snap)
    values = {"brightness": np.mean(brightness), "saturation": np.mean(saturation),
              "chroma_noise": np.median(noise) if noise else 0, "luma_std": np.mean(spread)}
    ok = values["brightness"] >= 16 and values["luma_std"] >= 5
    return {"ok": bool(ok), "reason": "" if ok else "plain screen", **{k: round(float(v), 5) for k, v in values.items()}}


for probe in sorted(CANDIDATES.glob("*/c*/probe.json")):
    folder = probe.parent
    if args.sources and folder.parent.name not in args.sources or (folder / "features.json").exists():
        continue
    result = read_json(probe)
    if result["ok"]:
        result = measure(folder)
    write_json(folder / "features.json", result)
    print(folder.relative_to(CANDIDATES), result, flush=True)
