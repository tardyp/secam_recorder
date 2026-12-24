#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Compares colour filters on every chunk, moving areas included, without writing the stages.

M1 of measure.py needs two looks at the same thing, so it only sees static areas, where averaging frames cannot fail. Here the
second look is made from the first: with n the noise of the decoded colour and w a drawn noise of the same covariance, the noises of
A1 = A + a w and A2 = A - w / a are uncorrelated. The filter is given A1 (all frames) and judged against A2, anywhere in the picture.
The errors only rank the filters: they are optimistic, by up to a half, because the drawn noise lacks the bursts of the real one.
"""
import argparse
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from scipy.ndimage import uniform_filter

import filters
import measure
import metrics
import stages
from filters import Look

ALPHA = 0.5
LAGS = 64
EDGE = 8 ** 2               # local variance of luma
LEFT, RIGHT = 40, 20        # chroma samples left out: the start of the line has twice the noise of the rest


def looks_of(folder: Path) -> list[Look]:
    sequence = measure.Sequence(folder)
    return [Look(n, sequence.parity(n), f["luma"]["luma"], (f["repair"]["clean"] * metrics.CODES).astype(np.float32))
            for n, f in sorted(sequence.frames.items())]


def still_masks(looks: list[Look]) -> list[np.ndarray]:
    """Samples whose luma does not change over frames n - 2 to n + 2."""
    at = {f.number: f for f in looks}
    result = []
    for f in looks:
        around = [at[n].luma for n in range(f.number - 2, f.number + 3) if n in at]
        result.append(metrics.static_mask(around) if len(around) > 2 else np.zeros(f.colour.shape, bool))
    return result


class Noise:
    """Noise of the decoded colour, from static looks two frames apart: spectrum along the line, and sd by local contrast of luma.

    The noise power near edges is 1.3 to 1.8 times that of flat areas; the level of the carrier hardly tells anything.
    """

    def __init__(self, looks, still):
        self.spectrum, self.sd = [], []
        self.limits = np.quantile(np.concatenate([contrast(f).ravel()[::7] for f in looks]), np.linspace(0, 1, 11)[1:-1])
        for k in (0, 1):
            power, number = np.zeros(10), np.zeros(10)
            pairs = [(a, b, m) for a, b, m in zip(looks, looks[2:], still) if b.number == a.number + 2 and a.parity == b.parity]
            cut = [[filters.split(p, a.parity, k)[:, LEFT:-RIGHT] for p in ((b.colour - a.colour) / np.sqrt(2), m, self.bins(a), contrast(a) > EDGE)]
                   for a, b, m in pairs]
            cut = [(d, m & (np.abs(d) < 60), i, edge) for d, m, i, edge in cut]
            for d, m, i, _ in cut:
                power += np.bincount(i[m], d[m] ** 2, 10)
                number += np.bincount(i[m], minlength=10)
            self.sd.append(np.sqrt(power / np.maximum(number, 1)))
            self.spectrum.append([self.measure([(d / self.sd[k][i], m & (edge == e)) for d, m, i, edge in cut]) for e in (False, True)])

    @staticmethod
    def measure(parts):
        products, counts = np.zeros(LAGS), np.zeros(LAGS)
        for d, m in parts:
            d = np.where(m, d, 0)
            for lag in range(LAGS):
                products[lag] += (d[:, lag:] * d[:, :d.shape[1] - lag]).sum()
                counts[lag] += (m[:, lag:] & m[:, :m.shape[1] - lag]).sum()
        r = products / np.maximum(counts, 1) * np.hanning(2 * LAGS + 1)[LAGS:-1]
        full = np.zeros(512)
        full[:LAGS], full[-LAGS + 1:] = r, r[:0:-1]
        spectrum = np.maximum(np.fft.rfft(full).real, 0)
        return spectrum / np.fft.irfft(spectrum, 512)[0]

    def bins(self, f):
        return np.searchsorted(self.limits, contrast(f))

    def draw(self, f, rng):
        n, h = f.colour.shape
        white, bins, edge = np.fft.rfft(rng.normal(size=(n, 512)), axis=1), self.bins(f), contrast(f) > EDGE
        result = np.empty((n, h), np.float32)
        for k in (0, 1):
            lines = slice((f.parity + k) % 2, None, 2)
            flat, sharp = (np.fft.irfft(white[lines] * np.sqrt(s), 512, axis=1)[:, :h] for s in self.spectrum[k])
            result[lines] = np.where(edge[lines], sharp, flat) * self.sd[k][bins[lines]]
        return result


def contrast(f):
    """Local variance of luma."""
    return np.maximum(uniform_filter(f.y * f.y, (3, 7)) - uniform_filter(f.y, (3, 7)) ** 2, 0)


def recorrupt(looks: list[Look], noise: Noise, seed=0) -> tuple[list[Look], list[np.ndarray]]:
    rng = np.random.default_rng(seed)
    first, second = [], []
    for f in looks:
        w = noise.draw(f, rng)
        first.append(f.with_colour(f.colour + ALPHA * w))
        second.append(f.colour - w / ALPHA)
    return first, second


class Score:
    """Mean of (D(A1) - A2)^2 less the noise of A2, by kind of area."""

    def __init__(self, looks, first, second, still):
        self.first, self.second, self.areas = first, second, []
        for f, s in zip(looks, still):
            y = f.y
            inside = np.zeros(y.shape, bool)
            inside[4:-4, LEFT:-RIGHT] = True
            moving = np.zeros(y.shape, bool) if s.mean() == 0 else ~s
            self.areas.append({"all": inside, "still": inside & s, "moving": inside & moving, "edges": inside & (contrast(f) > EDGE),
                               "dark": inside & (y < 60)})

    def __call__(self, filtered) -> dict:
        result = {}
        for area in ("all", "still", "moving", "edges", "dark"):
            e = d = n = 0.0
            for c, a1, a2, where in list(zip(filtered, self.first, self.second, self.areas))[4:]:      # recursion settles
                m = where[area]
                e += ((c - a2)[m] ** 2).sum(dtype=float)
                d += ((a1.colour - a2)[m] ** 2).sum(dtype=float)
                n += m.sum()
            result[area] = (e - d / (1 + ALPHA ** 2)) / n if n > 20000 else np.nan
        return result


def static_m1(looks, filtered, still) -> float:
    """M1 on the real pairs, for causal filters; checks the scores on made pairs."""
    values = []
    for a, b, c, m in list(zip(looks, looks[2:], filtered, still))[4:]:
        if b.number == a.number + 2 and a.parity == b.parity and m.mean() > 0.01:
            m = m.copy()
            m[:, :LEFT] = m[:, -RIGHT:] = m[:4] = m[-4:] = False
            values.append(metrics.M1_heldout(c[m], a.colour[m], b.colour[m]))
    return float(np.mean(values)) if values else np.nan


SPOTS = {"8x8": (8, 8, 1, 20), "1 frame": (16, 16, 4, 20), "faint 8x8": (8, 8, 1, 8)}      # samples, lines, shown in one frame out of, codes


def retention(look_list, plain, run, size) -> float:
    """Share kept of coloured spots added without any change of luma: lips, a badge."""
    width, height, every, amplitude = size
    spots = np.zeros_like(look_list[0].colour)
    for i, l in enumerate(range(20, len(spots) - 40, 48)):
        for j, x in enumerate(range(LEFT + 6, 310, 48)):
            spots[l:l + height, x:x + width] = amplitude * (-1) ** (i + j)
    spots = uniform_filter(spots, (1, 5))
    shown = [f.number % every == 0 for f in look_list]
    kept = run([f.with_colour(f.colour + spots * s) for f, s in zip(look_list, shown)])
    parts = [((c - p) * spots).sum() for c, p, s in zip(kept, plain, shown) if s][2:]
    return float(np.mean(parts) / (spots ** 2).sum())


CANDIDATES = {
    "none": filters.none,
    "blur 3x3": filters.blur,
    "fusion ±4": filters.fusion,
    "guided 3x3": filters.guided,
    "recursive": filters.recursive,
    "patches, 1 frame": lambda f: filters.patches(f, (0,)),
    "patches, 2 past": filters.patches,
    "patches, 2 past, strong": lambda f: filters.patches(f, hc=0.25),
    "app": lambda f: [c for _, c in stages.restore(f, "colour-noise")],
    "patches, t±1": lambda f: filters.patches(f, (-1, 0, 1)),
    "patches, t±2": lambda f: filters.patches(f, (-2, -1, 0, 1, 2)),
}


def race(folder: Path, names=None) -> dict:
    looks = looks_of(folder)
    still = still_masks(looks)
    first, second = recorrupt(looks, Noise(looks, still))
    score = Score(looks, first, second, still)
    result = {}
    for name in names or CANDIDATES:
        run = CANDIDATES[name]
        plain = run(looks)
        result[name] = score(run(first))
        result[name]["M1"] = static_m1(looks, plain, still) if name != "patches, t±2" else np.nan      # it has seen B
        result[name].update({spot: retention(looks, plain, run, size) for spot, size in SPOTS.items()})
    return result


def relative(results: list[dict], name: str, column: str) -> float:
    """Error summed over the chunks, relative to the decoder's."""
    used = [c for c in results if np.isfinite(c[name][column]) and np.isfinite(c["none"][column])]
    return sum(c[name][column] for c in used) / sum(c["none"][column] for c in used) if used else np.nan


def summary(results: dict[str, dict]) -> str:
    chunks, columns = list(results.values()), ("all", "still", "moving", "edges", "dark", "M1")
    lines = ["| Filter | " + " | ".join(columns) + " | worst, moving | " + " | ".join(SPOTS) + " |", "|---" * (len(columns) + 2 + len(SPOTS)) + "|"]
    for name in chunks[0]:
        cells = [relative(chunks, name, c) for c in columns]
        cells.append(max((relative([c], name, "moving") for c in chunks if np.isfinite(c["none"]["moving"])), default=np.nan))
        cells += [np.mean([c[name][spot] for c in chunks]) for spot in SPOTS]
        lines.append(f"| {name} | " + " | ".join("n/a" if np.isnan(v) else f"{v:.2f}" for v in cells) + " |")
    return "\n".join(lines)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data", default="deck", help="folder of test_data/research: deck (see deck.py) or baseline")
    parser.add_argument("--chunks", nargs="+")
    parser.add_argument("--filters", nargs="+", choices=CANDIDATES)
    args = parser.parse_args()
    root = measure.BASELINE.parent / args.data
    chunks = args.chunks or sorted(p.name for p in root.iterdir() if not p.name.startswith("synthetic-"))
    names = args.filters and ["none", *(n for n in args.filters if n != "none")]
    with ProcessPoolExecutor(6) as pool:
        results = dict(zip(chunks, pool.map(race, [root / c for c in chunks], [names] * len(chunks))))
    print(summary(results))
