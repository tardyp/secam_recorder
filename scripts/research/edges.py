#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Measures how colour follows sharp edges of luma, where the true colour jumps too, before and after filters.sharpen.

Overshoot: coloured halos. Slow rise: colour that bleeds to the right (JointAndGuided, idea 2).
"""
import argparse
from concurrent.futures import ProcessPoolExecutor

import numpy as np

import filters
import measure
import metrics
import race

BEFORE, AFTER = 10, 60      # chroma samples


def profiles(looks) -> tuple[list, list]:
    """Colour across the edges, from 0 before to 1 after, for Db and Dr."""
    found = [], []
    for f in looks[2::6]:
        y, c = f.y, f.colour
        n, h = y.shape
        for l in range(4, n - 4):
            line = (y[l - 1] + 2 * y[l] + y[l + 1]) / 4
            jump = np.abs(line[4:] - line[:-4])
            x = 20
            while x < h - AFTER - 20:
                e = x + 2
                if jump[x] <= 15 or jump[x] < jump[x - 4:x + 5].max() or line[e + 5:e + AFTER].std() >= 5 or line[e - BEFORE:e - 3].std() >= 5:
                    x += 1
                    continue
                left, right = c[l, e - BEFORE:e - 4].mean(), np.median(c[l, e + AFTER - 15:e + AFTER])
                if abs(right - left) > 12:
                    found[(l - f.parity) % 2].append((c[l, e - BEFORE:e + AFTER] - left) / (right - left))
                x += 20
    return found


def measure_chunk(folder) -> list:
    looks = race.looks_of(folder)
    clean = filters.patches(looks)
    return [profiles([f.with_colour(c) for f, c in zip(looks, planes)]) for planes in (clean, filters.sharpen(clean))]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data", default="deck", help="folder of test_data/research: deck (see deck.py) or baseline")
    root = measure.BASELINE.parent / parser.parse_args().data
    chunks = sorted(p for p in root.iterdir() if not p.name.startswith("synthetic-"))
    with ProcessPoolExecutor(6) as pool:
        results = list(pool.map(measure_chunk, chunks))
    print("| Tape | Component | Edges | Overshoot, % | 10-90 % rise, samples | Sharpened: overshoot | rise |\n" + "|---" * 7 + "|")
    for tape in sorted({c.name.rsplit("-c", 1)[0] for c in chunks}):
        for k, name in enumerate(("Db", "Dr")):
            cells, count = [], 0
            for stage in (0, 1):
                every = [p for c, r in zip(chunks, results) if c.name.startswith(tape) for p in r[stage][k]]
                count = count or len(every)
                middle = np.median(every, axis=0) if len(every) >= 25 else np.full(BEFORE + AFTER, np.nan)
                cells += [f"{100 * (middle.max() - 1):.0f}", f"{metrics.M4_edge_width(100 * middle):.1f}"]
            print(f"| {tape} | {name} | {count} | " + " | ".join(cells) + " |")
