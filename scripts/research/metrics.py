"""Measurements asked for by the notes on denoising (.omp/scratch/*.md).

Planes are field lines x samples. The same component comes back every other line, and on a given line every other frame.
"""
import numpy as np
from scipy.ndimage import binary_dilation, gaussian_filter1d, uniform_filter, uniform_filter1d

CODES = 84.0                # 8-bit Cb or Cr codes per unit of Db or Dr


def robust_sigma(d) -> float:
    """Noise sd of a, given the difference d of two independent looks at it (FmDemodDomain, idea 3)."""
    return float(np.median(np.abs(d)) / (0.6745 * np.sqrt(2)))


def hp(a, n=15):
    """Horizontal high-pass a - box_n(a) (FmDemodDomain, idea 3)."""
    return a - uniform_filter1d(a, n, axis=-1)


def noise_meter_R(re, im, sign_rows) -> float:
    """Envelope noise over phase noise: near 1 if noise came after the deck's limiter, near 0.05 if before (FmDemodDomain, idea 3)."""
    z = (re[sign_rows].astype(float) + 1j * im[sign_rows])[:, 20:-20]
    e, phi = hp(np.log(np.abs(z) + 1e-6)), hp(np.unwrap(np.angle(z), axis=1))
    return robust_sigma(e[2:] - e[:-2]) / robust_sigma(phi[2:] - phi[:-2])


def local_q(t):
    """Local noise power of the discriminator above the chroma band (FmDemodDomain, idea 3)."""
    return uniform_filter1d((t - uniform_filter1d(t, 9, axis=-1)) ** 2, 15, axis=-1)


def flat_mask(luma, clean):
    """Chroma samples in areas of even luma and colour, away from the streaks that follow edges (FmDemodDomain, section 4).

    Even: local sd over 9 samples x 3 lines under 2 codes, or 1.5 times that of the quietest fifth of a noisy picture.
    """
    luma = luma.astype(float)
    mean = uniform_filter(luma, (3, 9))
    sd = np.sqrt(np.maximum(uniform_filter(luma * luma, (3, 9)) - mean * mean, 0))
    # Steps of more than 6 codes. Colour is first averaged over 7 lines of the same component, so that noise is not taken for an edge.
    colour = np.empty_like(clean, dtype=float)
    for k in (0, 1):
        colour[k::2] = uniform_filter(clean[k::2].astype(float) * CODES, (7, 5))
    edges = (np.abs(mean[:, 8:] - mean[:, :-8]) > 6)[:, ::2]
    edges = np.pad(edges, ((0, 0), (2, 2))) | np.pad(np.abs(colour[:, 6:] - colour[:, :-6]) > 6, ((0, 0), (3, 3)))
    edges[1:] |= edges[:-1].copy()              # the two components do not change at the same places
    edges[:-1] |= edges[1:].copy()
    # An edge upsets the 1.9 us de-emphasis for about 30 chroma samples to its right.
    kernel = np.zeros((1, 61), bool)
    kernel[0, 28:] = True
    streaks = binary_dilation(edges, kernel)
    flat = (sd < max(2.0, 1.5 * np.percentile(sd, 20)))[:, ::2] & ~streaks
    flat[:, :30] = flat[:, -20:] = False
    return flat


def static_mask(lumas, tolerance=2.0):
    """Chroma samples without motion over successive frames, from luma averaged over 9 samples x 3 lines (TemporalMultiFrame, section 4).

    Successive frames may differ by `tolerance` codes, or by 4 times the noise on a noisy tape (8 codes at most): a fixed limit
    would reject every sample of a long sequence sooner or later. Averages of 4 frames, where slow motion shows, must agree within `tolerance`.
    """
    smooth = np.stack([uniform_filter(y.astype(np.float32), (3, 9))[:, ::2] for y in lumas])
    still = np.ones(smooth.shape[1:], bool)
    for d in np.abs(np.diff(smooth, axis=0)):
        still &= d < np.clip(4 * np.median(d) / 0.6745, tolerance, 8)
    if len(smooth) >= 8:
        means = smooth[:len(smooth) // 4 * 4].reshape(-1, 4, *still.shape).mean(axis=1)
        still &= np.ptp(means, axis=0) < tolerance
    return still


def vertical_rho(clean, flat_mask) -> float:
    """Correlation of the colour noise between lines l and l+2: above 0.3, vertical fusion will not help (FmDemodDomain, section 4)."""
    c, both = hp(clean.astype(float)), flat_mask[2:] & flat_mask[:-2]
    a, b = c[:-2][both], c[2:][both]
    return float((a * b).sum() / np.sqrt((a * a).sum() * (b * b).sum()))


def fusion_gain(clean, flat_mask) -> float:
    """Noise left by a 1-2-1 average of lines l-2, l, l+2; 0.61 if lines are independent (FmDemodDomain, section 4)."""
    c = hp(clean.astype(float))
    fused = (c[:-4] + 2 * c[2:-2] + c[4:]) / 4
    m = flat_mask[:-4] & flat_mask[2:-2] & flat_mask[4:]
    return float(np.sqrt((fused[m] ** 2).mean() / (c[2:-2][m] ** 2).mean()))


def M1_heldout(DA, A, B) -> float:
    """Error of D(A) against an independent look B, less B's own noise (JointAndGuided, section 5)."""
    return float(np.mean((DA - B) ** 2) - np.mean((A - B) ** 2) / 2)


def M2_detail(DA, A, B) -> float:
    """Share of the detail kept; takes high-passed samples (JointAndGuided, section 5)."""
    return float(np.cov(DA, B)[0, 1] / np.cov(A, B)[0, 1])


def M3_temporal_sd(stack, static_mask) -> tuple[float, float]:
    """Temporal sd in static areas: fine grain, and blotches wider than a Gaussian of 8 samples (JointAndGuided, section 5)."""
    wide = gaussian_filter1d(stack, 8, axis=-1)
    return tuple(float(np.sqrt(part.var(axis=0, ddof=1)[static_mask].mean())) for part in (stack - wide, wide))


def M4_edge_width(profile) -> float:
    """10-90 % width of an edge between two plateaus, in samples (JointAndGuided, section 5)."""
    p = np.asarray(profile, float)
    ends = max(3, len(p) // 8)
    low, high = np.median(p[:ends]), np.median(p[-ends:])
    if high - low < 1:              # codes: the edge is gone
        return float("nan")
    p = (p - low) / (high - low)
    if not np.isfinite(p).all() or p.max() < 0.9 or p.min() > 0.1:
        return float("nan")
    middle = int(np.argmax(p >= 0.5))

    def crossing(i, level):         # between i and i + 1
        return i + (level - p[i]) / (p[i + 1] - p[i])
    start = next((i for i in range(middle - 1, -1, -1) if p[i] <= 0.1), None)
    end = next((i for i in range(max(middle - 1, 0), len(p) - 1) if p[i + 1] >= 0.9), None)
    if start is None or end is None:
        return float("nan")
    return float(crossing(end, 0.9) - crossing(start, 0.1))


def M5_noise_vs_luma(c_t, c_t2, y, bins=8) -> list[float]:
    """Noise sd per luma bin from 16 to 235, from high-passed looks two frames apart; nan under 500 samples (JointAndGuided, section 5)."""
    which = np.clip((y - 16) / 219 * bins, 0, bins - 1).astype(int)
    d = c_t2 - c_t
    return [robust_sigma(d[which == b]) if (which == b).sum() >= 500 else float("nan") for b in range(bins)]


def M6_flat_fidelity(out, truth, mask) -> tuple[float, float]:
    """Mean of out - truth over an area, and ratio of their distances to neutral, for (Cb, Cr) pairs in the last axis (JointAndGuided, section 5)."""
    a, b = out[mask].mean(axis=0) - 128, truth[mask].mean(axis=0) - 128
    return float(np.abs(a - b).max()), float(np.hypot(*a) / max(np.hypot(*b), 1e-9))


def temporal_ratios(stack, static_mask, flat_mask) -> tuple[float, float]:
    """V8/V1 (1/8 if frames are independent) and V1/Vs (low if the noise is a fixed pattern) (TemporalMultiFrame, section 4).

    `stack` holds successive looks at the same component. Vs is taken on the high-passed colour of the static areas that are
    also flat, since picture detail would pass for a fixed pattern, and so is its V1; nan if there are few of them.
    """
    s = stack[:, static_mask]
    groups = s[:len(s) // 8 * 8].reshape(-1, 8, s.shape[1]).mean(axis=1)
    v8, v1 = groups.var(axis=0, ddof=1).mean(), s.var(axis=0, ddof=1).mean()
    both = static_mask & flat_mask
    high = hp(stack)[:, both]
    return float(v8 / v1), float(high.var(axis=0, ddof=1).mean() / (high ** 2).mean()) if both.mean() > 0.005 else float("nan")


def carrier_level(frame) -> tuple[float, float]:
    """Median carrier amplitude in codes, and share of clipped chroma bytes, of an input frame (AcquisitionAndLuma, section 4)."""
    u, v = frame[:, 1::4].astype(float), frame[:, 3::4].astype(float)
    chroma = frame[:, 1::2]
    return float(np.median(np.hypot(u - 128, (v - 128) * 1.4456))), float(((chroma <= 1) | (chroma >= 254)).mean())
