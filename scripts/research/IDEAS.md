# Where each idea plugs in

The notes are in `.omp/scratch/`. To try an idea:

1. Pick a seam.
2. Write the replacement stage with `stages.write` into `test_data/research/<exp>/<chunk>/frame-*/`.
3. Run `secam-pipeline rerun --from <next stage> --frame-dir test_data/research/baseline/<chunk>/frame-* --out <same exp frame dir>`, once per frame.
4. Run `measure.py --compare test_data/research/<exp>`.

`measure.py` alone writes the baseline and `test_data/reports/measurements.md`, i.e. the measurements each note asks for first.
The baseline has no `00-input` nor `40-discriminator`: if you need them, get them with `secam-pipeline snapshot`.

`--compare` judges the colour of `70-repair` (M1 to M4) and of `80-output` (M6), so an experiment must contain `70-repair`:
- the result of a new `75-*` stage must also be written as `70-repair`, the only one that `80-output` reads;
- changes of `20-luma` or `80-output` alone are not measured: apply the functions of `metrics.py` to their arrays.

| Note → idea | Seam (reads → replaces) |
|---|---|
| AcquisitionAndLuma 1 banded luma shrinkage; 7 luma dropout repair; Temporal 3 recursive luma | `20-luma` → `20-luma` |
| AcquisitionAndLuma 2 meter; FmDemod 3 noise meter; Joint 4 squelch | `00-input`, `30-bell`, `50-tracking` → measurement only (`metrics.carrier_level`, `noise_meter_R`, `local_q`) |
| AcquisitionAndLuma 4 line-jitter registration, 5 continuous phase; Temporal 7 per-line alignment | `00-input` → `10-field-lines` |
| FmDemod 2a porch padding; FmDemod 6, 7 (only if R ≈ 1) | `10-field-lines` → `30-bell` / `40-discriminator` |
| FmDemod 2b half-sample, 2c clamp, 5 MAP de-emphasis; Joint 2 shelf, 3 Y/C delay | `40-discriminator` + `50-tracking` → `60-colour` |
| FmDemod 4 repair before de-emphasis with veto; Temporal 2 space-time click repair; Learned 5 click mask | `40-discriminator` + `50-tracking` + `60-colour` → `70-repair` |
| FmDemod 1 vertical fusion; Joint 1 luma-guided, 6, 8; Temporal 1 recursive fusion, 6 MC fusion; Learned 1–3, 7 | `70-repair` (+ `20-luma`, `30-bell`, other frames) → `70-repair` (or new `75-*` stage) |
| Temporal 4 temporal prior for tracking | `50-tracking` of frames t−1, t → `50-tracking` |
| Joint 7 colour killer; Learned 6 missing component per line | `70-repair` + `20-luma` → `80-output` |
| Joint 5 raw archive / two-pass; Acquisition 3 & Temporal 5 multi-pass | input `video.yuv` (already the app's raw format) |

## Results so far

Run `deck.py` once, then `race.py`, `race_luma.py` and `edges.py`; they work in memory and need no stage folder.

**The chunks are not what a deck delivers.** Decks undo a pre-emphasis of the divided chroma with a bell at 1.0715 MHz (LA7337 data sheet).
vhs-decode does not, hence halos of 30 to 77 % after colour edges and 2 to 4 times the noise power in `baseline`. With the bell (`deck`) the overshoot is
0 to 1 % on the three tapes, with nothing fitted. Do not tune a filter on `baseline`, and do not correct halos before seeing them on a real capture.

Error power left by each filter, on `deck` (18 chunks; the decoder is 1). "Worst" is the moving areas of the worst chunk:

| Colour filter | Moving | M1 | Worst | Faint 8x8 spot kept |
|---|---|---|---|---|
| fusion ±4 (FmDemod 1) | 0.44 | 0.54 | 0.59 | 96 % |
| guided 3x3 (Joint 1) | 0.38 | 0.49 | 0.58 | 78 % |
| recursive (Temporal 1) | 0.29 | 0.32 | 0.95 | 96 % |
| **patches, 2 past frames** | 0.16 | 0.32 | 0.28 | 88 % |
| patches, t±2 (second pass only) | 0.03 | n/a | 0.20 | 88 % |

- `sharpen` after `patches` nearly halves the width of colour edges (18-27 to 10-16 samples) and still leaves less than half the noise.
  On `baseline` it would only strengthen the halos: its strength must follow the edges measured on the tape.
- Luma: averaging 2 past frames leaves 0.41 of the error and keeps thin lines. Adding the next lines gives 0.17 to 0.24, but keeps only
  66 to 80 % of faint lines and visibly flattens fur: not by default.
- The level of the carrier (|z|) does not predict the noise (sd within 1.5 times over its deciles); the contrast of luma does. Not pursued.
- The first 60 chroma samples of a line have about 10 times the noise power of the rest. Not explained: it may come from the porch that
  vhs-decode regenerates.

A real capture must settle: halos or slow edges (`edges.py`), and the start of the lines.
