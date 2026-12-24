#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Downloads and decodes 2 s of RF at 20 positions of each source."""
import argparse
import threading

from secamlib import chip, flac
from secamlib.common import CANDIDATES, DATA, SLOTS, rf_to_video, seed, sources, write_json
from secamlib.fetch import fetch_range, run_parallel

SAMPLES = 80_000_000
MIB = 1 << 20

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--sources", nargs="+")
parser.add_argument("--workers", type=int, default=4, help="simultaneous downloads")
chip.add_options(parser)
args = parser.parse_args()
processing = threading.Semaphore(2)


def probe(source: dict, i: int) -> None:
    folder = CANDIDATES / source["id"] / f"c{i:02}"
    if (folder / "probe.json").exists():
        return
    header, info = flac.read_header(source["url"], DATA / "sources" / source["id"])
    segment = (info["size"] - info["audio_start"]) / SLOTS
    offset = info["audio_start"] + int(segment * (i + 0.1))
    part, rf = folder / "rf.part", folder / "probe.flac"
    for extra in (0, 8, 16):
        fetch_range(source["url"], offset, offset + (32 + extra) * MIB, part)
        with processing:
            body = part.read_bytes()
            samples = flac.decode_s16(header, body)
        if len(samples) >= SAMPLES:
            break
    with processing:
        write_json(folder / "candidate.json", {"source": source["id"], "index": i, "offset": offset,
                                               "bytes_per_sample": len(body) / len(samples)})
        flac.write_flac(samples[:SAMPLES], rf)
        del samples, body
        try:
            frames = rf_to_video(rf, folder, seed(source["id"], i), chip.options(args))
            result = {"ok": frames >= 40, "reason": "" if frames >= 40 else "too few frames", "frames": frames}
        except ValueError as error:
            result = {"ok": False, "reason": str(error), "frames": 0}
        finally:
            rf.unlink()
        write_json(folder / "probe.json", result)
    print(folder.relative_to(DATA), result, flush=True)


chosen = sources(args.sources)
for s in chosen:
    flac.read_header(s["url"], DATA / "sources" / s["id"])      # cached before the threads need it
run_parallel([lambda s=s, i=i: probe(s, i) for i in range(SLOTS) for s in chosen], args.workers)
