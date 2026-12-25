#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Judges the halo removal of the application on a deck without the bell (deck-halos, see deck.py), against the same tapes on a real one.

The last row shows the harm done to a deck that needs nothing.
"""
from concurrent.futures import ProcessPoolExecutor

import numpy as np

import edges
import filters
import measure
import metrics
import race
import stages

ROOT = measure.BASELINE.parent


def measure_chunk(chunk: str) -> dict:
    truth, halos = (race.looks_of(ROOT / deck / chunk) for deck in ("deck", "deck-halos"))
    still, at = race.still_masks(truth), {f.number: f for f in truth}
    result = {}
    for name, looks in {"deck-halos": halos, "deck-halos, halos removed": stages.restore_folder(ROOT / "deck-halos" / chunk, halos, "halos"),
                        "deck": truth, "deck, halos removed": stages.restore_folder(ROOT / "deck" / chunk, truth, "halos")}.items():
        errors = [(f.colour - at[f.number].colour)[4:-4, race.LEFT:-race.RIGHT] ** 2 for f in looks if f.parity == at[f.number].parity]
        result[name] = edges.profiles(looks), edges.noise(looks, still, filters.none(looks)), float(np.mean(errors))
    return result


if __name__ == "__main__":
    with ProcessPoolExecutor(4) as pool:
        results = list(pool.map(measure_chunk, sorted(p.name for p in (ROOT / "deck").iterdir())))
    print("| Colour | Overshoot Db / Dr, % | 10-90 % rise Db / Dr, samples | Noise power, codes² | Squared error against deck |\n" + "|---" * 5 + "|")
    for name in results[0]:
        middle = [np.median([p for r in results for p in r[name][0][k]], axis=0) for k in (0, 1)]
        print(f"| {name} | " + " / ".join(f"{100 * (m.max() - 1):.0f}" for m in middle) + " | "
              + " / ".join(f"{metrics.M4_edge_width(100 * m):.0f}" for m in middle)
              + f" | {np.nanmean([r[name][1] for r in results]):.1f} | {np.mean([r[name][2] for r in results]):.1f} |")
