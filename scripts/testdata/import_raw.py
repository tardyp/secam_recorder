#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Adds a raw recording of the app ("données brutes" folder) to the candidates."""
import argparse
from pathlib import Path

from secamlib.chip import FRAME_BYTES, write_index
from secamlib.common import CANDIDATES, SLOTS, write_json

CHUNK, PROBE = 500, 50      # frames
SHORTEST = 82               # scripts/research/measure.py reads up to this frame
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("folder", type=Path)
parser.add_argument("--name", required=True)
args = parser.parse_args()

if (CANDIDATES / f"own-{args.name}").exists():
    raise SystemExit(f"{args.name} is already imported: choose another name, or delete {CANDIDATES / f'own-{args.name}'} and its chunks")
path = (args.folder / "video.yuv").resolve()
if not path.exists():
    raise SystemExit(f"{path} does not exist")
frames = path.stat().st_size // FRAME_BYTES     # the last frame may be cut if the disk was full
if frames < SHORTEST:
    raise SystemExit(f"{path}: {frames} frames, at least {SHORTEST} are needed")
count, length = max(1, min(SLOTS, frames // CHUNK)), min(CHUNK, frames)     # a short recording makes a single, shorter chunk
with path.open("rb") as video:
    for i in range(count):
        start = i * frames // count
        folder = CANDIDATES / f"own-{args.name}" / f"c{i:02}"
        folder.mkdir(parents=True, exist_ok=True)
        video.seek(start * FRAME_BYTES)
        (folder / "video.yuv").write_bytes(video.read(PROBE * FRAME_BYTES))
        write_index(folder / "index.csv", PROBE)
        write_json(folder / "candidate.json", {"source": f"own-{args.name}", "index": i, "start": start, "frames": length, "video": str(path)})
        write_json(folder / "probe.json", {"ok": True, "reason": "", "frames": PROBE})
print(f"{count} candidates in {CANDIDATES / f'own-{args.name}'}")
