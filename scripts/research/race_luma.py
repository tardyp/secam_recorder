#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Compares luma filters on every chunk, as race.py does for colour, and the share they keep of thin or faint details."""
import argparse
from concurrent.futures import ProcessPoolExecutor
from dataclasses import replace
from pathlib import Path

import numpy as np
from scipy.ndimage import uniform_filter

import filters
import measure
import metrics
import race
import stages

LAGS, MARGIN = 32, 40       # luma samples
AREAS = "all", "still", "moving", "edges", "dark"


def contrast(y):
    return np.maximum(uniform_filter(y * y, (3, 13)) - uniform_filter(y, (3, 13)) ** 2, 0)


def inner(mask):
    mask = mask.copy()
    mask[:4] = mask[-4:] = mask[:, :MARGIN] = mask[:, -MARGIN:] = False
    return mask


def noise_of(looks, pairs):
    """Sd by local contrast, and spectrum along the line, of the change of still areas over two frames."""
    limits = np.quantile(np.concatenate([contrast(f.luma).ravel()[::13] for f in looks]), np.linspace(0, 1, 11)[1:-1])
    power, number = np.zeros(10), np.zeros(10)
    cut = [((b.luma - a.luma) / np.sqrt(2), inner(m), np.searchsorted(limits, contrast(a.luma))) for a, b, m in pairs]
    for d, m, i in cut:
        power += np.bincount(i[m], d[m] ** 2, 10)
        number += np.bincount(i[m], minlength=10)
    sd = np.sqrt(power / np.maximum(number, 1))
    products, counts = np.zeros(LAGS), np.zeros(LAGS)
    for d, m, i in cut:
        d = np.where(m, d / sd[i], 0)
        for lag in range(LAGS):
            products[lag] += (d[:, lag:] * d[:, :720 - lag]).sum()
            counts[lag] += (m[:, lag:] & m[:, :720 - lag]).sum()
    r, full = products / counts * np.hanning(2 * LAGS + 1)[LAGS:-1], np.zeros(1024)
    full[:LAGS], full[-LAGS + 1:] = r, r[:0:-1]
    spectrum = np.maximum(np.fft.rfft(full).real, 0)
    return limits, sd, spectrum / np.fft.irfft(spectrum, 1024)[0]


def details(lines: int) -> dict:
    """Added patterns, and the number of frames among which one shows them."""
    thin, stripes = np.zeros((lines, 720), np.float32), np.zeros((lines, 720), np.float32)
    for i, l in enumerate(range(20, lines - 30, 16)):
        for x in range(80, 620, 90):
            thin[l, x:x + 45] = (-1) ** i
            stripes[l:l + 6, x:x + 45] = 6 * np.sin(2 * np.pi * np.arange(45) / 8)
    return {"line 25": (25 * thin, 1), "line 10": (10 * thin, 1), "line 25, 1 frame": (25 * thin, 4), "stripes 6": (stripes, 1)}


CANDIDATES = {
    "none": filters.luma_none,
    "bands": filters.luma_bands,
    "2 past": lambda f: filters.luma_patches(f, h=0.5),
    "4 past": lambda f: filters.luma_patches(f, (-4, -3, -2, -1), h=0.5),
    "2 past, ±1 line": lambda f: filters.luma_patches(f, lines=1, h=0.5),
    "2 past, ±1 line, gentle": lambda f: filters.luma_patches(f, lines=1),
    "app": lambda f: [y for y, _ in stages.restore(f, "luma-noise")],
    "app, next lines": lambda f: [y for y, _ in stages.restore(f, "luma-noise,next-lines")],
    "2 past, ±2 lines": lambda f: filters.luma_patches(f, lines=2, h=0.5),
}


def compare(folder: Path) -> dict:
    looks = race.looks_of(folder)
    still = [np.repeat(m, 2, axis=1) for m in race.still_masks(looks)]
    pairs = [(a, b, m) for a, b, m in zip(looks, looks[2:], still) if b.number == a.number + 2]
    limits, sd, spectrum = noise_of(looks, pairs)
    rng, first, second = np.random.default_rng(0), [], []
    for f in looks:
        white = np.fft.rfft(rng.normal(size=(len(f.luma), 1024)), axis=1)
        w = np.fft.irfft(white * np.sqrt(spectrum), 1024, axis=1)[:, :720] * sd[np.searchsorted(limits, contrast(f.luma))]
        first.append(replace(f, luma=(f.luma + race.ALPHA * w).astype(np.float32)))
        second.append(f.luma - w / race.ALPHA)
    results = {}
    for name, run in CANDIDATES.items():
        r = results[name] = {}
        made, plain = run(first), run(looks)
        for area in AREAS:
            error = count = 0.0
            for f, a1, a2, s, c in list(zip(looks, first, second, still, made))[4:]:
                m = inner({"all": np.ones_like(s), "still": s, "moving": ~s, "edges": contrast(f.luma) > 64, "dark": f.luma < 60}[area])
                error += ((c - a2)[m] ** 2).sum(dtype=float) - ((a1.luma - a2)[m] ** 2).sum(dtype=float) / (1 + race.ALPHA ** 2)
                count += m.sum()
            r[area] = error / count if count > 20000 else np.nan
        filtered = {f.number: c for f, c in zip(looks, plain)}
        r["M1"] = np.mean([metrics.M1_heldout(filtered[a.number][inner(m)], a.luma[inner(m)], b.luma[inner(m)])
                           for a, b, m in pairs[4:] if inner(m).mean() > 0.01])
        for detail, (pattern, every) in details(len(looks[0].luma)).items():
            shown = [f.number % every == 0 for f in looks]
            kept = run([replace(f, luma=f.luma + pattern * s) for f, s in zip(looks, shown)])
            r[detail] = np.mean([((k - p) * pattern).sum() for k, p, s in list(zip(kept, plain, shown))[4:] if s]) / (pattern ** 2).sum()
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data", default="deck", help="folder of test_data/research: deck (see deck.py) or baseline")
    root = measure.BASELINE.parent / parser.parse_args().data
    with ProcessPoolExecutor(6) as pool:
        chunks = list(pool.map(compare, sorted(p for p in root.iterdir() if not p.name.startswith("synthetic-"))))
    kept = list(details(276))
    print("| Filter | " + " | ".join([*AREAS, "M1", *kept]) + " |\n" + "|---" * (len(AREAS) + len(kept) + 2) + "|")
    for name in CANDIDATES:
        ratios = [race.relative(chunks, name, k) for k in (*AREAS, "M1")]
        print(f"| {name} | " + " | ".join(f"{v:.2f}" for v in [*ratios, *(np.mean([c[name][k] for c in chunks]) for k in kept)]) + " |")
