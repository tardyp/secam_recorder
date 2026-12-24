"""Candidate denoising filters for the colour and luma of the field lines, tried by race.py.

Colour planes are in 8-bit codes, field lines x 360; a line carries Db or Dr, alternately. `Look` is one frame of a sequence.
Filters take the list of looks and return one filtered colour plane per look.
"""
from dataclasses import dataclass, replace

import numpy as np
from scipy.ndimage import convolve1d, gaussian_filter, uniform_filter, uniform_filter1d
from scipy.signal import lfilter

from metrics import robust_sigma

RATE = 6.75                 # chroma samples per microsecond


@dataclass
class Look:
    number: int
    parity: int                 # field lines l with l % 2 == parity carry Db
    luma: np.ndarray            # codes, lines x 720
    colour: np.ndarray          # codes, lines x 360

    @property
    def y(self):
        """Luma at the chroma samples, band-limited like the chroma."""
        if "_y" not in self.__dict__:
            self.__dict__["_y"] = convolve1d(self.luma, [1 / 9, 2 / 9, 3 / 9, 2 / 9, 1 / 9], axis=1, mode="nearest")[:, ::2].astype(np.float32)
        return self._y

    def with_colour(self, colour):
        return replace(self, colour=colour.astype(np.float32))


def box(a, lines, samples):
    return uniform_filter(a, (lines, samples), mode="nearest")


def shifted(a, dl, dx=0):
    """a[l + dl, x + dx], and where it exists."""
    n, h = a.shape
    l, x = np.arange(n) + dl, np.arange(h) + dx
    inside = ((l >= 0) & (l < n))[:, None] & ((x >= 0) & (x < h))[None, :]
    return a[np.clip(l, 0, n - 1)][:, np.clip(x, 0, h - 1)], inside


def split(a, parity, k):
    """Lines of component k (0 is Db)."""
    return a[(parity + k) % 2::2]


def sigmas(looks) -> np.ndarray:
    """Colour noise of Db and Dr: the smaller of the estimates from the next line and from two frames earlier, over the sequence."""
    result = []
    for k in (0, 1):
        spatial = np.median([robust_sigma(np.diff(split(f.colour, f.parity, k)[:, 20:-20], axis=0)) for f in looks])
        pairs = [(a, b) for a, b in zip(looks, looks[2:]) if b.number == a.number + 2 and a.parity == b.parity]
        temporal = np.median([robust_sigma(split(b.colour - a.colour, a.parity, k)[:, 20:-20]) for a, b in pairs]) if pairs else np.inf
        result.append(min(spatial, temporal))
    return np.array(result, np.float32)


def sigma_plane(look, s):
    """Noise of each line, as a column."""
    return np.where(np.arange(len(look.colour)) % 2 == look.parity, s[0], s[1])[:, None]


def luma_sigma(looks) -> float:
    return float(np.median([robust_sigma((b.y - a.y)[:, 20:-20]) for a, b in zip(looks, looks[1:])]))


# --- one frame

def none(looks):
    return [f.colour for f in looks]


def blur(looks, sx=3.0, sl=3.0):
    result = []
    for f in looks:
        out = np.empty_like(f.colour)
        for k in (0, 1):
            out[k::2] = gaussian_filter(f.colour[k::2], (sl / 2, sx), mode="nearest")
        result.append(out)
    return result


def excess_weight(e, expected):
    """1 where the distance e is what noise alone explains, then falls (FmDemodDomain, idea 1)."""
    u = np.maximum(e / expected - 1, 0)
    return 1 / (1 + u + u * u / 2 + u * u * u / 6)


def fusion(looks, reach=(2, 4), width=15):
    """Mean of the neighbouring lines of the same component whose colour differs by no more than noise (FmDemodDomain, idea 1)."""
    s = sigmas(looks)
    result = []
    for f in looks:
        v = 2 * sigma_plane(f, s) ** 2
        total, weight = f.colour.copy(), np.ones_like(f.colour)
        for dl in [d for r in reach for d in (-r, r)]:
            other, inside = shifted(f.colour, dl)
            w = excess_weight(uniform_filter1d((f.colour - other) ** 2, width, axis=1, mode="nearest"), v) * inside
            total += w * other
            weight += w
        result.append(total / weight)
    return result


def guided_planes(f, ry=3, rx=3, eps=1e-4, guard=2.0):
    """Db and Dr on every line, from a local linear model of luma (JointAndGuided, idea 1)."""
    y, size = f.y / 219, (2 * ry + 1, 2 * rx + 1)
    lines = np.arange(len(y))
    planes = []
    for k in (0, 1):
        carries = (lines % 2 == (f.parity + k) % 2)[:, None]
        m = carries * np.ones_like(y)
        c = f.colour
        s = box(m, *size)
        my, mc = box(m * y, *size) / s, box(m * c, *size) / s
        a = (box(m * y * c, *size) / s - my * mc) / (box(m * y * y, *size) / s - my * my + eps)
        b = mc - a * my
        g = box(a, *size) * y + box(b, *size)
        if guard:
            own = np.flatnonzero(carries[:, 0])
            d = uniform_filter1d(c[own] - g[own], 5, axis=1, mode="nearest")
            sd = 1.4826 * np.median(np.abs(d))
            t = uniform_filter1d(np.clip(d * d / (guard * sd) ** 2 - 1, 0, 1), 5, axis=1, mode="nearest")
            fix = np.zeros_like(g)
            fix[own] = t * d
            fix = fix + (shifted(fix, 1)[0] + shifted(fix, -1)[0]) / 2 * ~carries
            g = g + fix
        planes.append(g)
    return planes


def own_lines(f, planes):
    return np.where((np.arange(len(f.y)) % 2 == f.parity)[:, None], *planes)


def guided(looks, **options):
    return [own_lines(f, guided_planes(f, **options)) for f in looks]


# --- several frames

def recursive_planes(looks, floor=0.1):
    """Db and Dr on every line, updated by each frame (TemporalMultiFrame, idea 1). Only looks at the past."""
    s2, sy = sigmas(looks) ** 2, luma_sigma(looks)
    state = variance = previous = last = None
    everything = []
    for f in looks:
        n = len(f.colour)
        parity, y = f.parity, f.colour
        if state is None or last != f.number - 1:
            up, down = shifted(y, -1)[0], shifted(y, 1)[0]
            up[0], down[-1] = down[0], up[-1]
            mid = (up + down) / 2
            own = np.arange(n)[:, None] % 2
            state = [np.where(own == (parity + k) % 2, y, mid).astype(np.float32) for k in (0, 1)]
            variance = [np.where(own == (parity + k) % 2, s2[k], 4 * s2[k]) for k in (0, 1)]
        else:
            e = box(f.y - previous, 5, 9)
            still = np.median(np.abs(e)) / 0.6745
            gain = np.maximum(e * e / (9 * max(still, 0.15 * sy) ** 2) - 1, 0)
            own = np.arange(n)[:, None] % 2 == parity
            d = uniform_filter1d(y - np.where(own, *state), 9, axis=1, mode="nearest")
            d = (shifted(d, -2)[0] + d + shifted(d, 2)[0]) / 3
            for k in (0, 1):
                lines = slice((parity + k) % 2, None, 2)
                still = max(np.median(np.abs(d[lines])) / 0.6745, 0.2 * np.sqrt(s2[k]))
                d[lines] = np.maximum(d[lines] ** 2 / (9 * still ** 2) - 1, 0)
            gain += np.maximum(d, np.maximum(shifted(d, -1)[0], shifted(d, 1)[0]))
            gain = np.minimum(gain, 50)
            up, down = shifted(y, -1)[0], shifted(y, 1)[0]
            up[0], down[-1] = down[0], up[-1]
            mid = (up + down) / 2
            new_state, new_variance = [], []
            for k in (0, 1):
                mine = np.arange(n)[:, None] % 2 == (parity + k) % 2
                old = state[k]
                pm = variance[k] + s2[k] * (0.002 + gain)
                bend = (shifted(old, -1)[0] + shifted(old, 1)[0]) / 2 - old
                kg = np.where(mine, np.maximum(pm / (pm + s2[k]), floor), pm / (pm + s2[k] / 2 + bend ** 2 / (1 + gain)))
                new_state.append((old + kg * (np.where(mine, y, mid) - old)).astype(np.float32))
                new_variance.append((1 - kg) * pm)
            state, variance = new_state, new_variance
        previous, last = f.y, f.number
        everything.append(state)
    return everything


def recursive(looks, **options):
    return [own_lines(f, planes) for f, planes in zip(looks, recursive_planes(looks, **options))]


def neighbours(frames, lines, samples=0, step=3):
    """Offsets (dt, dl, dx) at which the same component is found: the parity alternates from frame to frame."""
    return [(dt, dl, dx) for dt in frames for dl in range(-lines, lines + 1) for dx in range(-samples, samples + 1, step)
            if (dt + dl) % 2 == 0 and (dt, dl, dx) != (0, 0, 0)]


def patches(looks, frames=(-2, -1, 0), lines=4, samples=0, step=3, hy=0.03, hc=0.5, pilot=None, slack=1.2):
    """Mean of the samples of the same component whose surroundings look the same in luma and in colour, up to noise.

    `pilot` cleans the colour that the comparisons are made on, not the one that is averaged.
    """
    guide = looks if pilot is None else [f.with_colour(c) for f, c in zip(looks, pilot(looks))]
    s, s_guide, sy = sigmas(looks), sigmas(guide), max(luma_sigma(looks), 0.3)
    if pilot is not None:
        s_guide = np.maximum(s_guide, 0.3 * s)
    at = {f.number: (f, g) for f, g in zip(looks, guide)}
    offsets = neighbours(frames, lines, samples, step)
    result = []
    for f, own in zip(looks, guide):
        v = 2 * sigma_plane(f, s_guide) ** 2
        total, weight = f.colour.copy(), np.ones_like(f.colour)
        for dt, dl, dx in offsets:
            g, other = at.get(f.number + dt, (None, None))
            if g is None or (g.parity != f.parity) != (dt % 2 != 0):
                continue
            colour, inside = shifted(g.colour, dl, dx)
            ey = box((f.y - shifted(g.y, dl, dx)[0]) ** 2, 3, 5)
            ec = uniform_filter1d((own.colour - shifted(other.colour, dl, dx)[0]) ** 2, 15, axis=1, mode="nearest")
            ec = (shifted(ec, -2)[0] + 2 * ec + shifted(ec, 2)[0]) / 4
            u = np.maximum(ey / (2 * sy * sy) - 1.3, 0) * hy + np.maximum(ec / v - slack, 0) * hc
            w = np.exp(-u) * inside
            total += w * colour
            weight += w
        result.append((total / weight).astype(np.float32))
    return result


def sharpen(planes, zero=0.1, ratio=3.0):
    """Raises the colour above `zero` MHz, up to `ratio` times, to undo the slow edges that decks leave. Only for denoised colour."""
    a, b = 2 * RATE / (2 * np.pi * zero), 2 * RATE / (2 * np.pi * zero * ratio)
    result = []
    for c in planes:
        base = np.median(c[:, :12], axis=1, keepdims=True)
        out = lfilter([(1 + a) / (1 + b), (1 - a) / (1 + b)], [1, (1 - b) / (1 + b)], c - base, axis=1)
        result.append((out + base).astype(np.float32))
    return result


# --- luma, 720 samples per line

def full_sigma(looks) -> float:
    return float(np.median([robust_sigma((b.luma - a.luma)[:, 40:-40]) for a, b in zip(looks, looks[1:])]))


def luma_none(looks):
    return [f.luma for f in looks]


def luma_patches(looks, frames=(-2, -1), lines=0, h=1.0, slack=1.2):
    """Mean with the same place in the previous frames, and with the next lines, where the surroundings differ by no more than noise."""
    v = 2 * full_sigma(looks) ** 2
    at = {f.number: f for f in looks}
    offsets = [(dt, dl) for dt in (*frames, 0) for dl in range(-lines, lines + 1) if (dt, dl) != (0, 0)]
    result = []
    for f in looks:
        total, weight = f.luma.astype(np.float32), np.ones_like(f.luma)
        for dt, dl in offsets:
            g = at.get(f.number + dt)
            if g is None or len(g.luma) != len(f.luma):
                continue
            other, inside = shifted(g.luma, dl)
            w = np.exp(-h * np.maximum(box((f.luma - other) ** 2, 3, 9) / v - slack, 0)) * inside
            total += w * other
            weight += w
        result.append((total / weight).astype(np.float32))
    return result


def luma_bands(looks, k=1.0, floor=0.3, planes=None):
    """Turns down each horizontal band where it is no stronger than its noise (AcquisitionAndLuma, idea 1)."""
    planes = planes or luma_none(looks)
    parts = []
    for y in planes:
        c, waves = y, []
        for s in (1, 2, 4):
            low = c / 2 + (np.roll(c, s, 1) + np.roll(c, -s, 1)) / 4
            low[:, :s], low[:, -s:] = c[:, :s], c[:, -s:]
            waves.append(c - low)
            c = low
        parts.append((c, waves))
    # Noise of each band from the change of a still picture between two frames.
    noise = [np.median([robust_sigma((b[1][i] - a[1][i])[:, 40:-40]) for a, b in zip(parts, parts[1:])]) for i in range(3)]
    result = []
    for low, waves in parts:
        out = low
        for w, s in zip(waves, noise):
            e = box(w * w, 3, 7) + 1e-6
            out = out + np.maximum(floor, np.maximum(e - k * s * s, 0) / e) * w
        result.append(out)
    return result


def then(first, second):
    """Runs a filter on the result of another."""
    return lambda looks: second([f.with_colour(c) for f, c in zip(looks, first(looks))])
