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
