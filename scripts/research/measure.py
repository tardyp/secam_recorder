#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Measures the decoder on every chunk (test_data/reports/measurements.md), or an experiment against it."""
import argparse
import math
from pathlib import Path

import numpy as np
from scipy.ndimage import gaussian_filter

import metrics
import stages
from secamlib.chip import FRAME_BYTES, HALF, ROWS, TOP, field_line
from secamlib.common import CHUNKS, DATA, read_json

BASELINE = DATA / "research" / "baseline"
STAGES = ["field-lines", "luma", "bell", "tracking", "carrier", "colour", "repair", "output"]
STILL = 16                  # frames without motion for a pixel to count as static


def dump(chunk: str) -> Path:
    out = BASELINE / chunk
    if not out.exists():
        start, end = (0, 25) if chunk.startswith("synthetic-") else (50, 82)
        temporary = out.with_name(out.name + ".part")
        stages.snapshot(CHUNKS / chunk / "video.yuv", temporary, start, end, STAGES)
        temporary.rename(out)
    return out


class Sequence:
    """The frames of a chunk that share the geometry of most of them. An experiment only has the stages it replaces."""

    def __init__(self, folder: Path, baseline: Path | None = None):
        loaded = {int(f.name[6:]): {**(stages.load(baseline / f.name) if baseline else {}), **stages.load(f)} for f in stages.frames(folder)}
        loaded = {n: f for n, f in loaded.items() if "field-lines" in f}       # not on plain screens
        phases = {n: f["field-lines"]["meta"]["phase"] for n, f in loaded.items()}
        usual = max(phases.values(), key=list(phases.values()).count) if phases else 0
        self.frames = {n: f for n, f in loaded.items() if abs(phases[n] - usual) <= 1
                       and len(f["luma"]["luma"]) == len(next(g for m, g in loaded.items() if phases[m] == usual)["luma"]["luma"])}

    def __bool__(self) -> bool:
        return bool(self.frames)

    def clean(self, n: int) -> np.ndarray:
        """Colour in 8-bit codes."""
        return self.frames[n]["repair"]["clean"].astype(float) * metrics.CODES

    def parity(self, n: int) -> int:
        return self.frames[n]["tracking"]["meta"]["dbParity"]

    def pairs(self) -> list[tuple[int, int]]:
        """Frames showing the same component on the same lines."""
        return [(n, n + 2) for n in self.frames if n + 2 in self.frames and self.parity(n) == self.parity(n + 2)]

    def still(self, numbers) -> np.ndarray:
        mask = metrics.static_mask([self.frames[n]["luma"]["luma"] for n in numbers])
        mask[:, :30] = mask[:, -20:] = False
        return mask

    def run(self) -> tuple[list[int], np.ndarray] | None:
        """The STILL successive frames with most static samples, if at least 1 %."""
        starts = [n for n in self.frames if all(n + k in self.frames for k in range(STILL))]
        # The parity alternates, unless the tracker failed or the chip changed field.
        starts = [n for n in starts if all(self.parity(n + k) == self.parity(n + k % 2) for k in range(STILL))]
        best = max(((n, self.still(range(n, n + STILL))) for n in starts[::4]), key=lambda s: s[1].mean(), default=None)
        return (list(range(best[0], best[0] + STILL)), best[1]) if best and best[1].mean() > 0.01 else None


def mean(values) -> float:
    values = [v for v in values if not math.isnan(v)]
    return sum(values) / len(values) if values else math.nan


def held_out(base: Sequence, filtered) -> dict:
    """M1 and M2 of `filtered(n)` against the unfiltered frame n + 2, on samples static over the three frames."""
    m1, m2 = [], []
    for a, b in base.pairs():
        if a + 1 not in base.frames:
            continue
        still = base.still((a, a + 1, b))
        if still.mean() < 0.01:
            continue
        da, plain, other = filtered(a), base.clean(a), base.clean(b)
        m1.append(metrics.M1_heldout(da[still], plain[still], other[still]))
        m2.append(metrics.M2_detail(*(metrics.hp(c)[still] for c in (da, plain, other))))
    return {"M1": mean(m1), "M2": mean(m2)}


def temporal(base: Sequence, sequence: Sequence) -> dict:
    found = base.run()
    if not found:
        return {"M3 fine": math.nan, "M3 wide": math.nan, "V8/V1": math.nan, "V1/Vs": math.nan}
    numbers, still = found
    stacks = [np.stack([sequence.clean(n) for n in numbers[k::2]]) for k in (0, 1)]
    fine, wide = np.mean([metrics.M3_temporal_sd(s, still) for s in stacks], axis=0)
    result = {"M3 fine": fine, "M3 wide": wide, "V8/V1": math.nan, "V1/Vs": math.nan}
    # Groups of 8 looks need all the frames of the dump that follow each other.
    longest = [[n for n in sequence.frames if n % 2 == k] for k in (0, 1)]
    longest = [s for s in longest if len(s) >= 16 and len({base.parity(n) for n in s}) == 1]
    if longest:
        everywhere = base.still(sorted(base.frames))
        if everywhere.mean() > 0.01:
            first = next(iter(base.frames.values()))
            flat = metrics.flat_mask(first["luma"]["luma"], first["repair"]["clean"])
            ratios = [metrics.temporal_ratios(np.stack([sequence.clean(n) for n in s]), everywhere, flat) for s in longest]
            result["V8/V1"], result["V1/Vs"] = np.mean(ratios, axis=0)
    return result


def noise_by_luma(base: Sequence) -> tuple[list[float], bool]:
    """M5, and whether it comes from static samples only."""
    pairs = base.pairs()
    stills = [base.still((a, a + 1, b) if a + 1 in base.frames else (a, b)) for a, b in pairs]
    is_static = bool(stills) and np.mean([s.mean() for s in stills]) > 0.01
    c, c2, y = [], [], []
    for (a, b), still in zip(pairs, stills):
        m = still if is_static else np.ones_like(still)
        c.append(metrics.hp(base.clean(a))[m])
        c2.append(metrics.hp(base.clean(b))[m])
        y.append(base.frames[a]["luma"]["luma"][:, ::2][m])
    if not pairs:
        return [math.nan] * 8, False
    return metrics.M5_noise_vs_luma(np.concatenate(c), np.concatenate(c2), np.concatenate(y)), is_static


def card_areas(sim: dict, n: int) -> list[np.ndarray]:
    """Output rows x chroma samples of the settled part of each colour bar, and of each neutral step's patch."""
    frame = sim["frames"][n]
    line = field_line(np.arange(ROWS), sim["firstActiveFieldLine"], frame["phase"], frame["lineOffset"])[:, None]
    t = ((np.arange(HALF) * 2 - 360) / 13.5)[None, :]
    bars = [(line > 40) & (line < 95) & (t > -26 + 6.5 * (b + 0.7)) & (t < -26 + 6.5 * (b + 0.95)) for b in range(8)]
    patches = [(line > 165) & (line < 215) & (np.abs(t + 26 - (s + 0.5) * 52 / 6 - 1.2) < 0.6) for s in range(6)]
    return bars + patches


def on_card(chunk: str, sequence: Sequence) -> dict:
    """M4 at the hue edge and M6 on the flat areas of the synthetic card."""
    sim = read_json(CHUNKS / chunk / "sim.json")
    truth = np.memmap(CHUNKS / chunk / "truth.yuv", np.uint8, "r").reshape(-1, ROWS, 2 * 720)
    profiles, errors, saturations, means = [], [], [], []
    chroma = lambda f: np.stack([f[:, 1::4], f[:, 3::4]], axis=-1).astype(float)
    for n, frame in sequence.frames.items():
        top = sim["firstActiveFieldLine"] + TOP + sim["frames"][n]["lineOffset"]
        lines = np.arange(222, 258) - top
        lines = lines[stages.is_db(frame["tracking"])[lines]]
        middle = 180 + round(10 * 6.75)
        profiles.append(-sequence.clean(n)[lines, middle - 32:middle + 40].mean(axis=0))
        out, expected = chroma(frame["output"]["frame"]), chroma(truth[n])
        areas = card_areas(sim, n)
        both = [metrics.M6_flat_fidelity(out, expected, m) for m in areas]
        errors.append(max(e for e, _ in both))
        saturations.append(np.mean([s for (_, s), m in zip(both, areas) if np.hypot(*(expected[m].mean(axis=0) - 128)) > 5]))
        means.append([out[m].mean(axis=0) for m in areas])
    return {"M4": metrics.M4_edge_width(np.mean(profiles, axis=0)), "M6 error": np.mean(errors), "M6 saturation": np.mean(saturations),
            "areas": np.mean(means, axis=0)}


def table(title: str, header: list[str], rows: dict[str, list]) -> str:
    def show(v):
        return v if isinstance(v, str) else "n/a" if v is None or math.isnan(v) else f"{v:.3g}"
    lines = [f"## {title}", "", "| Chunk | " + " | ".join(header) + " |", "|---" * (len(header) + 1) + "|"]
    return "\n".join(lines + [f"| {name} | " + " | ".join(map(show, row)) + " |" for name, row in rows.items()]) + "\n"


def report(chunks: list[str]) -> str:
    level, noise, by_luma, over_time, held, cards = {}, {}, {}, {}, {}, {}
    for chunk in chunks:
        base = Sequence(dump(chunk))
        if not base:
            print(f"{chunk}: only plain screens")
            continue
        video = np.memmap(CHUNKS / chunk / "video.yuv", np.uint8, "r").reshape(-1, FRAME_BYTES)
        level[chunk] = np.mean([metrics.carrier_level(video[n].reshape(ROWS, -1)) for n in base.frames], axis=0).tolist()
        level[chunk][1] = f"{100 * level[chunk][1]:.3f}"
        r, rho, gain, flats = [], [], [], []
        for frame in base.frames.values():
            r.append(metrics.noise_meter_R(frame["bell"]["re"], frame["bell"]["im"], stages.sign_rows(frame["tracking"])))
            flat = metrics.flat_mask(frame["luma"]["luma"], frame["repair"]["clean"])
            flats.append(100 * flat.mean())
            if flat.mean() > 0.005:
                rho.append(metrics.vertical_rho(frame["repair"]["clean"], flat))
                gain.append(metrics.fusion_gain(frame["repair"]["clean"], flat))
        noise[chunk] = [mean(r), mean(rho), mean(gain), mean(flats)]
        values, is_static = noise_by_luma(base)
        by_luma[chunk] = [*values, "static" if is_static else "all"]
        t = temporal(base, base)
        over_time[chunk] = [t["V8/V1"], t["V1/Vs"], t["M3 fine"], t["M3 wide"]]
        h = held_out(base, base.clean)
        held[chunk] = [h["M1"], h["M2"]]
        if chunk.startswith("synthetic-"):
            c = on_card(chunk, base)
            cards[chunk] = [c["M4"], c["M6 error"], c["M6 saturation"]]
        print(chunk, flush=True)
    edges = [round(16 + 219 * b / 8) for b in range(9)]
    return "\n".join([
        "# Decoder measurements\n\nWritten by scripts/research/measure.py; definitions in metrics.py. Colour is in 8-bit codes.\n",
        table("A: carrier level", ["Median, codes", "Clipped, %"], level),
        table("R, ρ and fusion gain", ["R", "ρ", "Fusion gain", "Flat area, %"], noise),
        table("M5: noise by luma", [f"{a}-{b}" for a, b in zip(edges, edges[1:])] + ["Samples"], by_luma),
        table("M3 and temporal ratios (static areas)", ["V8/V1", "V1/Vs", "M3 fine", "M3 wide"], over_time),
        table("M1 and M2 of the unfiltered decoder", ["M1", "M2"], held),
        table("M4 and M6 (synthetic card)", ["M4, chroma samples", "M6 error, codes", "M6 saturation"], cards)])


def compare(root: Path, chunks: list[str], sigma: tuple[float, float]) -> str:
    rows, cards, passes = {}, {}, {}
    changes, details, moved = [], [], []
    for chunk in chunks:
        if not (root / chunk).exists():
            continue
        if not all((f / stages.FOLDERS["repair"]).exists() for f in stages.frames(root / chunk)):
            raise SystemExit(f"{root / chunk}: 70-repair is missing, and M1 to M4 are measured on it (see IDEAS.md)")
        base, trial = Sequence(dump(chunk)), Sequence(root / chunk, dump(chunk))
        base.frames = {n: f for n, f in base.frames.items() if n in trial.frames}
        if not base:
            print(f"{chunk}: no frame in common")
            continue

        def blur(n):            # each component apart, hence every other line
            c, out = base.clean(n), np.empty_like(base.clean(n))
            for k in (0, 1):
                out[k::2] = gaussian_filter(c[k::2], (sigma[1] / 2, sigma[0]))
            return out
        plain, new, soft = (held_out(base, f) for f in (base.clean, trial.clean, blur))
        t0, t1 = temporal(base, base), temporal(base, trial)
        rows[chunk] = [plain["M1"], new["M1"], soft["M1"], new["M2"], soft["M2"], t0["M3 fine"], t1["M3 fine"], t0["M3 wide"], t1["M3 wide"]]
        if not math.isnan(plain["M1"]):
            changes.append(new["M1"] / plain["M1"] - 1)
            details.append(new["M2"] - soft["M2"])
        if chunk.startswith("synthetic-"):
            c0, c1 = on_card(chunk, base), on_card(chunk, trial)
            moved.append(float(np.abs(c1["areas"] - c0["areas"]).max()))
            cards[chunk] = [c0["M4"], c1["M4"], c0["M6 error"], c1["M6 error"], moved[-1]]
        print(chunk, flush=True)
    if not rows:
        raise SystemExit(f"no chunk in {root}")
    passes["M1 better on average"] = bool(changes) and np.mean(changes) < 0
    passes["M1 worse by more than 2 % on no chunk"] = bool(changes) and max(changes) <= 0.02
    passes["M2 at least that of the blur"] = bool(details) and np.mean(details) >= 0
    passes["M6 moves by less than 1 code"] = bool(moved) and max(moved) < 1
    verdict = "\n".join(f"- {'pass' if ok else 'FAIL'}: {rule}" for rule, ok in passes.items())
    return "\n".join([
        f"# {root.name} against the decoder\n\nBlur: Gaussian of {sigma[0]:g} chroma samples x {sigma[1]:g} field lines.\n",
        "## Acceptance (JointAndGuided, section 5)\n\n" + verdict + "\n",
        table("Static areas", ["M1 now", "M1 new", "M1 blur", "M2 new", "M2 blur", "M3 fine now", "M3 fine new", "M3 wide now", "M3 wide new"], rows),
        table("Synthetic card", ["M4 now", "M4 new", "M6 error now", "M6 error new", "M6 moved"], cards)])


def pair(text: str) -> tuple[float, float]:
    x, y = map(float, text.split(","))
    return x, y


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--chunks", nargs="+")
    parser.add_argument("--compare", type=Path, metavar="EXPERIMENT", help="folder laid out as test_data/research/baseline")
    parser.add_argument("--blur-sigma", type=pair, default=(3.0, 3.0), metavar="X,Y")
    args = parser.parse_args()
    chunks = args.chunks or sorted(p.parent.name for p in CHUNKS.glob("*/index.csv"))
    text = compare(args.compare.resolve(), chunks, args.blur_sigma) if args.compare else report(chunks)
    path = DATA / "reports" / (f"compare-{args.compare.resolve().name}.md" if args.compare else "measurements.md")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    print(path)
