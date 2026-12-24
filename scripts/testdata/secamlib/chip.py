"""Model of the MS2107 fed with composite SECAM and set to PAL, as `Decoder.swift` sees it.

The chip mixes the chroma with a free-running 4.43361875 MHz oscillator (U + jV), divides V by
1.4456, inverts it on alternate lines, and stretches one field to 576 rows.
"""
import json
from pathlib import Path

import numpy as np
from scipy import signal

from .tbc import Tbc

CARRIER = 4.43361875e6
STEP = 0.47675              # field lines per output row
V_GAIN = 1.4456
ROWS, WIDTH, HALF = 576, 720, 360
FRAME_BYTES = 2 * WIDTH * ROWS
TOP = 6                     # first output row, in field lines below the first active one


def field_line(row, first_active: int, phase: float, line_offset: int):
    """Field line shown by an output row (fractional)."""
    return first_active + TOP + line_offset + phase + row * STEP


def write_index(path: Path, frames: int) -> None:
    path.write_text("kind,value,timescale,bytes\n" + "".join(f"video,{n},25,{FRAME_BYTES}\n" for n in range(frames)))


def _filter(taps, data):
    return signal.fftconvolve(data, taps[None, :], mode="same", axes=1)


def _resampler(positions):
    """Catmull-Rom interpolation of rows at fixed positions."""
    base = np.floor(positions).astype(int)
    t = positions - base
    weights = np.stack([-t / 2 + t**2 - t**3 / 2, 1 - 2.5 * t**2 + 1.5 * t**3,
                        t / 2 + 2 * t**2 - 1.5 * t**3, -t**2 / 2 + t**3 / 2])

    def run(data):
        last = data.shape[1] - 1
        return sum(data[:, np.clip(base + k - 1, 0, last)] * weights[k] for k in range(4))
    return run


def _carrier_peak(chroma, fs) -> float:
    windowed = chroma * np.hanning(chroma.shape[1])
    power = (np.abs(np.fft.rfft(windowed, 4096, axis=1)) ** 2).sum(axis=0)
    freqs = np.fft.rfftfreq(4096, 1 / fs)
    power[freqs < 0.3e6] = 0
    return float(freqs[power.argmax()])


def _times_four(chroma, fs):
    """Undoes the recorder's division of the chroma FM by 4."""
    sos = signal.butter(4, [0.6e6, 1.6e6], "bandpass", fs=fs, output="sos")
    h = signal.hilbert(signal.sosfiltfilt(sos, chroma, axis=1), axis=1)
    size = np.abs(h)
    return np.median(size) * ((h / np.maximum(size, 1e-9)) ** 4).real


def simulate(tbc: Tbc, out: Path, seed: int, fixed_phase=None, slips=None, field_switch_prob=0.004, slip_prob=0.1,
             chroma_bw=1.3e6, chroma_level=40.0, luma_noise=0.5, chroma_noise=0.5, max_frames=None, is_db=None) -> dict:
    """Writes video.yuv, index.csv and sim.json (ground truth of the line tracking) and returns the latter.

    `slips` lists (frame, field line) where the V switch slips, besides the random ones.
    `is_db(field, lines)` tells which lines carry Db, if known.
    """
    p = tbc.params
    fs, first_line, height = float(p["sampleRate"]), p["firstActiveFieldLine"], p["fieldHeight"]
    active = slice(p["activeVideoStart"], p["activeVideoEnd"])
    lines = slice(first_line, p["lastActiveFieldLine"])
    scale = 219 / (p["white16bIre"] - p["black16bIre"])
    rng = np.random.default_rng(seed)

    centre = (p["activeVideoStart"] + p["activeVideoEnd"]) / 2
    pixels = centre + (np.arange(WIDTH) - WIDTH / 2) * fs / 13.5e6
    to_luma, to_chroma = _resampler(pixels), _resampler(pixels[::2])
    luma_taps = signal.firwin(31, 5.0e6, fs=fs)
    chroma_taps = signal.firwin(63, chroma_bw, fs=fs)
    time = (np.arange(p["fieldWidth"]) + np.arange(height)[:, None] * p["fieldWidth"]) / fs
    oscillator = 2 * np.exp(-2j * np.pi * CARRIER * time)

    start = next((i for i, f in enumerate(tbc.first) if f), None)
    if start is None:
        raise ValueError("no first field")
    count = (len(tbc) - start) // 2
    if max_frames is not None:
        count = min(count, max_frames)
    if count == 0:
        raise ValueError("no complete frame")

    def chroma_of(field):
        chroma = tbc.chroma[field].astype(np.float64)
        return (chroma - np.median(chroma[lines, active])) * scale

    sample = np.concatenate([chroma_of(start + 2 * n)[lines, active] for n in range(min(5, count))])
    peak, fix = _carrier_peak(sample, fs), None
    if 0.9e6 <= peak <= 1.3e6:
        fix = "x4"
        peak = _carrier_peak(_times_four(sample, fs), fs)
    if not 3.9e6 <= peak <= 4.8e6:
        raise ValueError(f"chroma carrier at {peak / 1e6:.3f} MHz")

    base_phase = float(rng.integers(20)) / 20 if fixed_phase is None else fixed_phase
    parity, k = 0, 0
    rows = np.arange(ROWS)

    def chip_field(n):
        """One output frame before gain and noise, and its ground truth."""
        nonlocal parity, k
        events = []
        if n > 0 and rng.random() < field_switch_prob:
            parity ^= 1
            events.append({"kind": "field"})
        field = start + 2 * n + parity
        # The other field is half a line lower.
        phase = base_phase + 0.5 * parity
        line_offset, phase = int(phase), round(phase - int(phase), 6)

        slip_lines = [line for frame, line in slips or [] if frame == n]
        if rng.random() < slip_prob:
            slip_lines.append(int(rng.integers(first_line, p["lastActiveFieldLine"])))
        toggles = np.zeros(height, int)
        for line in slip_lines:
            toggles[line:] += 1
            events.append({"kind": "slip", "line": line})
        v_sign = 1 - 2 * ((np.arange(height) + k + toggles) % 2)
        k_before, k = k, (k + len(slip_lines)) % 2

        chroma = chroma_of(field)
        if fix:
            chroma = _times_four(chroma, fs)
        cvbs = 16 + (tbc.luma[field].astype(np.float64) - p["black16bIre"]) * scale + chroma
        spin = np.exp(1j * rng.uniform(0, 2 * np.pi, (height, 1)))
        z = to_chroma(_filter(chroma_taps, cvbs * oscillator) * spin)
        y = to_luma(_filter(luma_taps, cvbs))
        v = z.imag * v_sign[:, None] / V_GAIN

        position = field_line(rows, first_line, phase, line_offset)
        low = np.floor(position).astype(int)
        f = (position - low)[:, None]
        stretch = lambda a: a[low] * (1 - f) + a[low + 1] * f

        shown = np.arange(low[0], low[-1] + 2)
        truth = {"tbcField": field, "parity": parity, "phase": phase, "lineOffset": line_offset, "k": k_before,
                 "events": events, "vSign": v_sign[shown].tolist()}
        if is_db is not None:
            truth["isDb"] = [int(d) for d in is_db(field, shown)]
        # |z| is measured before the V sign and gain.
        return stretch(y), stretch(z.real), stretch(v), np.abs(stretch(z)), truth

    out.mkdir(parents=True, exist_ok=True)
    (out / "index.csv").unlink(missing_ok=True)     # written last: its presence means that the video is complete
    ahead = [chip_field(n) for n in range(min(5, count))]
    level = np.median(np.concatenate([a[3][40:536].ravel() for a in ahead]))
    if level < 1e-6:
        raise ValueError("no chroma carrier")
    g = chroma_level / float(level)

    frames = []
    with (out / "video.yuv").open("wb") as video:
        for n in range(count):
            y, u, v, _, truth = ahead[n] if n < len(ahead) else chip_field(n)
            frame = np.empty((ROWS, 2 * WIDTH))
            frame[:, 0::2] = y + rng.normal(0, luma_noise, y.shape)
            frame[:, 1::4] = 128 + g * u + rng.normal(0, chroma_noise, u.shape)
            frame[:, 3::4] = 128 + g * v + rng.normal(0, chroma_noise, v.shape)
            video.write(np.clip(np.rint(frame), 1, 254).astype(np.uint8).tobytes())
            frames.append(truth)
    write_index(out / "index.csv", count)
    sim = {"seed": seed, "g": g, "carrierMHz": peak / 1e6, "carrierFix": fix, "firstActiveFieldLine": first_line,
           "parameters": {"fixed_phase": fixed_phase, "slips": slips, "field_switch_prob": field_switch_prob,
                          "slip_prob": slip_prob, "chroma_bw": chroma_bw, "chroma_level": chroma_level,
                          "luma_noise": luma_noise, "chroma_noise": chroma_noise, "max_frames": max_frames},
           "frames": frames}
    (out / "sim.json").write_text(json.dumps(sim))
    return sim


def add_options(parser) -> None:
    """Command-line options for the parameters of the model that are guesses."""
    for name, default in [("field-switch-prob", 0.004), ("slip-prob", 0.1), ("chroma-bw", 1.3e6), ("chroma-level", 40.0),
                          ("luma-noise", 0.5), ("chroma-noise", 0.5)]:
        parser.add_argument(f"--{name}", type=float, default=default)


def options(args) -> dict:
    return {name: getattr(args, name) for name in
            ("field_switch_prob", "slip_prob", "chroma_bw", "chroma_level", "luma_noise", "chroma_noise")}
