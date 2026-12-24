"""Synthetic SECAM test card, encoded as vhs-decode output, and its exact expected picture."""
from pathlib import Path

import numpy as np
from scipy import signal

from .chip import HALF, ROWS, WIDTH, field_line
from .tbc import write_tbc

FS = 17_734_475.0
PARAMS = {"fieldWidth": 1135, "fieldHeight": 313, "sampleRate": FS, "activeVideoStart": 185, "activeVideoEnd": 1107,
          "black16bIre": 16384, "white16bIre": 53248, "firstActiveFieldLine": 22, "lastActiveFieldLine": 310}
FRAMES = 25


def card(t_us, line, frame):
    """(Y, B-Y, R-Y) at a time from the line centre (us), an integer field line and a frame."""
    t, line = np.broadcast_arrays(np.asarray(t_us, float), np.asarray(line))
    y, b_y, r_y = np.zeros(t.shape), np.zeros(t.shape), np.zeros(t.shape)

    def paint(where, luma=None, b=None, r=None):
        for plane, value in ((y, luma), (b_y, b), (r_y, r)):
            if value is not None:
                plane[where] = value[where] if isinstance(value, np.ndarray) else value

    # 75 % colour bars.
    zone = (line >= 22) & (line < 100)
    for n, rgb in enumerate([(1, 1, 1), (1, 1, 0), (0, 1, 1), (0, 1, 0), (1, 0, 1), (1, 0, 0), (0, 0, 1), (0, 0, 0)]):
        r, g, b = (0.75 * c for c in rgb)
        luma = 0.299 * r + 0.587 * g + 0.114 * b
        paint(zone & (np.floor((t + 26) / 6.5) == n), luma, b - luma, r - luma)
    # Colour ramps at constant luma.
    zone = (line >= 100) & (line < 160)
    paint(zone & (t < 0), 0.5, -0.4 + 0.8 * (t + 26) / 26, 0)
    paint(zone & (t >= 0), 0.5, 0, -0.3 + 0.6 * t / 26)
    # Neutral luma steps, each with a coloured patch.
    zone, width = (line >= 160) & (line < 220), 52 / 6
    for n, luma in enumerate([0.10, 0.25, 0.40, 0.55, 0.70, 0.85]):
        paint(zone & (np.floor((t + 26) / width) == n), luma)
        paint(zone & (np.abs(t + 26 - (n + 0.5) * width) < 2), luma, 0.15, -0.10)
    # Thin coloured stripes, and a hue edge without a luma edge.
    zone = (line >= 220) & (line < 260)
    paint(zone, 0.5)
    for top, high in ((224, 1), (232, 2), (242, 4)):
        paint((line >= top) & (line < top + high) & (t >= -20) & (t < -5), r=0.3)
    paint(zone & (t >= 0) & (t < 10), b=0.2)
    paint(zone & (t >= 10) & (t < 20), b=-0.2)
    # Moving patch without a luma edge.
    left = -20 + 0.3 * frame
    paint((line >= 260) & (line < 310), 0.4)
    paint((line >= 275) & (line < 291) & (t >= left) & (t < left + 3), 0.4, -0.15, 0.25)

    blank = np.abs(t) > 26
    paint(blank, 0, 0, 0)
    return y, b_y, r_y


def is_db(field: int, lines):
    """625 lines per frame, so a given line changes component from one frame to the next."""
    return (np.asarray(lines) + 625 * (field // 2) + 313 * (field % 2)) % 2 == 0


def _bell(f_mhz):
    x = f_mhz / 4.286 - 4.286 / f_mhz
    return np.abs((1 + 16j * x) / (1 + 1.26 * 16j * x))


def encode(base: Path, seed: int, cnr_db=None) -> None:
    """Writes FRAMES frames of two identical fields as base.tbc, base_chroma.tbc and base.tbc.json.

    `cnr_db` is the ratio of the resting carrier to the noise in 1 MHz.
    """
    p, rng = PARAMS, np.random.default_rng(seed)
    n = np.arange(p["fieldWidth"])
    # The carrier rests on the back porch and until the end of the line; it is off around the sync.
    carrier = (n >= p["activeVideoStart"] - 80) & (n < p["activeVideoEnd"] + 20)
    t = (n - (p["activeVideoStart"] + p["activeVideoEnd"]) / 2) / FS * 1e6
    lines = np.arange(p["fieldHeight"])
    span = p["white16bIre"] - p["black16bIre"]
    lowpass, luma_lowpass = signal.firwin(63, 1.3e6, fs=FS), signal.firwin(63, 3.0e6, fs=FS)
    emphasis = signal.bilinear([1 / (2 * np.pi * 85e3), 1], [1 / (2 * np.pi * 255e3), 1], FS)

    luma_fields, chroma_fields = [], []
    for field in range(2 * FRAMES):
        y, b_y, r_y = card(t[None, :], lines[:, None], field // 2)
        db = is_db(field, lines)[:, None]
        colour = np.where(db, 1.505 * b_y, -1.902 * r_y)
        colour = signal.fftconvolve(colour, lowpass[None, :], mode="same", axes=1)
        colour = signal.lfilter(*emphasis, colour, axis=1)
        f = np.clip(np.where(db, 4.25 + 0.230 * colour, 4.40625 + 0.280 * colour), 3.9, 4.756)
        phase = 2 * np.pi * np.cumsum(f, axis=1) * 1e6 / FS + rng.uniform(0, 2 * np.pi, (len(lines), 1))
        chroma = 0.1 * span * _bell(f) / _bell(4.286) * np.cos(phase) * carrier
        if cnr_db is not None:
            power = (0.1 * span) ** 2 / 2
            chroma = chroma + rng.normal(0, np.sqrt(power * FS / 2 / 1e6 / 10 ** (cnr_db / 10)), chroma.shape)
        # As a VHS deck does; sharper edges would leak into the chroma.
        y = signal.fftconvolve(y, luma_lowpass[None, :], mode="same", axes=1)
        luma_fields.append(np.rint(p["black16bIre"] + y * span).astype("<u2"))
        chroma_fields.append(np.clip(np.rint(32768 + chroma), 0, 65535).astype("<u2"))
    write_tbc(base, luma_fields, chroma_fields, p, [f % 2 == 0 for f in range(2 * FRAMES)])


def write_truth(path: Path, sim: dict) -> None:
    """The card as an ideal decoder would show it, with the geometry of `sim`."""
    t = (np.arange(WIDTH) - WIDTH / 2) / 13.5
    temporary = path.with_suffix(".tmp")
    with temporary.open("wb") as file:
        for n, frame in enumerate(sim["frames"]):
            position = field_line(np.arange(ROWS), sim["firstActiveFieldLine"], frame["phase"], frame["lineOffset"])
            low = np.floor(position).astype(int)
            f = (position - low)[:, None]
            above, below = card(t[None, :], low[:, None], n), card(t[None, :], low[:, None] + 1, n)
            y, b_y, r_y = (a * (1 - f) + b * f for a, b in zip(above, below))
            out = np.empty((ROWS, 4 * HALF))
            out[:, 0::2] = 16 + 219 * y
            out[:, 1::4] = 128 + 224 * 0.564 * b_y[:, ::2]
            out[:, 3::4] = 128 + 224 * 0.713 * r_y[:, ::2]
            file.write(np.clip(np.rint(out), 1, 254).astype(np.uint8).tobytes())
    temporary.replace(path)
