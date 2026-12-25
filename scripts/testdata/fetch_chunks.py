#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Downloads 20 s of RF for each selected candidate and turns it into test_data/chunks/<source>-c<index>."""
import argparse
import math

from secamlib import chip, flac
from secamlib.common import CANDIDATES, CHUNKS, DATA, read_json, rf_to_video, seed, sources, write_json
from secamlib.fetch import fetch_range, run_parallel

FRAMES = 500
SAMPLES = 820_000_000       # vhs-decode loses a few frames at both ends of 20 s
MIB = 1 << 20

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--workers", type=int, default=4, help="simultaneous downloads")
chip.add_options(parser)
args = parser.parse_args()
selection = {source: entry["indices"] for source, entry in read_json(DATA / "selection.json").items()}


def copy_own(source: str, i: int) -> None:
    out, candidate = CHUNKS / f"{source}-c{i:02}", read_json(CANDIDATES / source / f"c{i:02}" / "candidate.json")
    if (out / "index.csv").exists():
        return
    out.mkdir(parents=True, exist_ok=True)
    with open(candidate["video"], "rb") as video, (out / "video.yuv").open("wb") as copy:
        video.seek(candidate["start"] * chip.FRAME_BYTES)
        for _ in range(candidate["frames"]):
            copy.write(video.read(chip.FRAME_BYTES))
    chip.write_index(out / "index.csv", candidate["frames"])


class Chunk:
    def __init__(self, source: dict, i: int):
        self.source, self.i = source, i
        self.candidate = CANDIDATES / source["id"] / f"c{i:02}"
        self.part = self.candidate / "rf.part"
        self.out = CHUNKS / f"{source['id']}-c{i:02}"
        self.header, self.info = flac.read_header(source["url"], DATA / "sources" / source["id"])
        self.probe = read_json(self.candidate / "candidate.json")

    @property
    def is_done(self) -> bool:
        return (self.out / "chunk.json").exists()

    def fetch(self, extra: int = 0) -> None:
        offset = self.probe["offset"]
        end = offset + math.ceil(SAMPLES * self.probe["bytes_per_sample"] * 1.03) + extra
        fetch_range(self.source["url"], offset, min(end, self.info["size"]), self.part)

    def convert(self) -> None:
        for attempt in range(6):
            samples = flac.decode_s16(self.header, self.part.read_bytes())
            at_end = self.probe["offset"] + self.part.stat().st_size >= self.info["size"]
            if len(samples) >= SAMPLES or at_end or attempt == 5:
                break
            self.fetch((attempt + 1) * 16 * MIB)
        self.out.mkdir(parents=True, exist_ok=True)
        rf = self.out / "rf.flac"
        flac.write_flac(samples[:SAMPLES], rf)
        del samples
        frames = rf_to_video(rf, self.out, seed(self.source["id"], self.i), chip.options(args), FRAMES)
        write_json(self.out / "chunk.json", {**self.probe, "frames": frames})
        self.part.unlink()
        print(self.out.relative_to(DATA), frames, "frames", flush=True)


for name, indices in selection.items():
    if name.startswith("own-"):
        for i in indices:
            copy_own(name, i)

known = {s["id"]: s for s in sources()}
chunks = [Chunk(known[name], i) for name, indices in selection.items() if name in known for i in indices]
missing = [c for c in chunks if not c.is_done]
run_parallel([c.fetch for c in missing], args.workers)
for chunk in missing:           # each needs a few GB of memory
    chunk.convert()

for part in CANDIDATES.glob("*/c*/rf.part"):
    if int(part.parent.name[1:]) not in selection.get(part.parent.parent.name, []):
        part.unlink()
