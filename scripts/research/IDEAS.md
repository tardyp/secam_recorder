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
| FmDemod 6, 7 (only if R ≈ 1) | `10-field-lines` + `50-tracking` → `55-carrier`, which `60-colour` demodulates (`40-discriminator` is for the tracking only) |
| FmDemod 2b half-sample, 2c clamp, 5 MAP de-emphasis; Joint 2 shelf, 3 Y/C delay | `55-carrier` + `50-tracking` → `60-colour` |
| FmDemod 4 repair before de-emphasis with veto; Temporal 2 space-time click repair; Learned 5 click mask | `55-carrier` + `60-colour` → `70-repair` |
| FmDemod 1 vertical fusion; Joint 1 luma-guided, 6, 8; Temporal 1 recursive fusion, 6 MC fusion; Learned 1–3, 7 | `70-repair` (+ `20-luma`, `30-bell`, other frames) → `70-repair` (or new `75-*` stage) |
| Temporal 4 temporal prior for tracking | `50-tracking` of frames t−1, t → `50-tracking` |
| Joint 7 colour killer; Learned 6 missing component per line | `70-repair` + `20-luma` → `80-output` |
| Joint 5 raw archive / two-pass; Acquisition 3 & Temporal 5 multi-pass | input `video.yuv` (already the app's raw format) |

## Results so far

Run `deck.py` once, then `race.py`, `race_luma.py`, `edges.py` and `halos.py`; they work in memory and need no stage folder.

**The chunks are not what a deck delivers.** Decks undo a pre-emphasis of the divided chroma with a bell at 1.0715 MHz (LA7337 data sheet).
vhs-decode does not, hence halos of 30 to 77 % after colour edges and about 4 times the noise power in `baseline`. With the bell (`deck`)
the overshoot is 0 to 2 % on the three tapes, with nothing fitted. Do not tune a filter on `baseline`.

`deck` also restores the broadcast pre-emphasis with its phase. Its first version did not: colour was 1 us late, with edges of 18 to 28
samples instead of 11 to 25, and a sharpening tuned on it (100 kHz, x3) overshoots by up to 34 % on the present one.

Error left by the colour filters on `deck` (18 chunks; the decoder is 1). Moving areas are scored on made pairs, which rank the filters but
flatter them; M1 uses real pairs, in still areas:

| Colour filter | Moving | Worst chunk, moving | M1 | Faint 8x8 spot kept |
|---|---|---|---|---|
| guided 3x3 (Joint 1) | 0.41 | 0.64 | 0.49 | 78 % |
| fusion ±4 (FmDemod 1) | 0.47 | 0.60 | 0.53 | 95 % |
| recursive (Temporal 1) | 0.36 | 0.74 | 0.33 | 96 % |
| **patches, 2 past frames** | 0.19 | 0.37 | 0.32 | 87 % |
| patches, t±1 | 0.18 | 0.38 | 0.32 | 88 % |
| patches, t±2 (second pass) | 0.10 | 0.32 | n/a | 87 % |

- One frame of delay (t±1) brings nothing over 2 past frames.
- `sharpen` after `patches` (200 kHz, x2) narrows colour edges from 11-25 to 8-22 samples, with at most 5 % overshoot, and the noise stays
  below that of the decoder on every chunk. Stronger settings overshoot by more than 10 % on some tape, or exceed that noise.

**Halos** (`halos.py`). `deck-halos` is a deck without the bell. After the x4 only the phase of the carrier is left, but the divided one had
a constant amplitude: `DeckBell` (`Stages.swift`) makes it again from the phase and applies the bell, which at baseband has a single pole.

| Colour | Overshoot Db / Dr, % | 10-90 % rise Db / Dr, samples | Noise power, codes² | Squared error against `deck` |
|---|---|---|---|---|
| deck-halos | 91 / 67 | 4 / 3 | 48.1 | 137.4 |
| deck-halos, halos removed | 0 / 1 | 21 / 38 | 5.0 | 6.8 |
| deck | 0 / 0 | 16 / 18 | 4.3 | 0 |
| deck, halos removed | 4 / 6 | 41 / 41 | 2.0 | 28.7 |

- Looking for the lost amplitude by iteration (constant amplitude before the recorder's filter, known phase after) brings nothing.
- The filter starts each line from the carrier at rest, as after the blanking. Starting from the colour of the first samples leaves more
  error in the 40 first ones (77 instead of 49), which `halos.py` does not count, but less on bnlp c00 and c16.
- On a real deck it smears colours: it must stay a choice of the user, or follow the overshoot measured on the tape.

| Luma filter | Moving | M1 | Faint thin line kept |
|---|---|---|---|
| bands (Acquisition 1) | 0.84 | 0.72 | 98 % |
| 2 past frames | 0.80 | 0.63 | 100 % |
| 2 past frames, ±1 line | 0.45 | 0.49 | 66 % |
| 2 past frames, ±1 line, gentle | 0.58 | 0.50 | 80 % |

- `app` in the races is the application's own code (`Restoration.swift`): 0.21, 0.38, 0.32 and 88 % for colour, 0.81 and 0.61 on moving
  luma (2 past frames, and with the gentle next lines), i.e. the same as here within 0.03. It measures the noise as it goes.
- Averaging luma over frames does little where the picture moves. Adding the next lines does more, but erases faint lines and fur.

## On real captures

Nine recordings of the adapter (6 to 13 s each, presumably one deck), imported with `import_raw.py`. Their stages were dumped to
`test_data/research/own/<chunk>` with `secam-pipeline snapshot --frames 50:130`, for `--data own`.

- **This deck has the bell**: no halos (overshoot of 1 % over all edges, against 67 to 91 % for `deck-halos`) but slow edges. `halos` only
  smears: 10-90 % rise from 24 / 33 to 43 / 40 samples (Db / Dr), and small red letters fade.
- **Colour lost**, as the slope of the filtered colour against the decoder's, over blocks of 32 x 16 pixels, in the 30 % most coloured ones of
  frames 40 to 50: `halos` keeps 62 to 95 % (median 74 %), `colour-noise` 89 to 100 % and `sharp-colour` 100 to 103 %. `Decoder.saturation` makes
  up for it, with the noise; leaving `halos` off is better on this deck.
- The noise power is 12 to 20 codes², 4 times that of `deck`, and comes after the limiter of the deck (R of 0.86 to 0.94).
- `app` colour: M1 of 0.25, moving 0.20 (worst tape 0.33), faint 8x8 spot kept at 84 %. No trail seen behind moving people.
- `app` luma: M1 of 0.90, and 0.77 with the next lines.
- `sharp-colour` after `colour-noise`: rise from 17 / 18 to 15 / 14 samples, overshoot of 3 % at most, noise power up by half but still
  under half that of the decoder.

They showed three defects of the decoder, now corrected (`Stages.swift`):
- **Bands of wrong colour**, 3 frames of 1960, below or above a missed slip of the V switch. In saturated blue the frequency is as plausible
  with either sign, but the carrier then has not the same size on Db and Dr lines: `LineTracker` compares them. The size of the line of the slip
  is odd, so the frequency alone tells where it is. Even small gains count there: asking for more undoes 99 moves, 93 of them good.
  Wrong lines on the RF chunks: 4 of 180,000, instead of 6.
- **Purple left edge**, +14 Cb and +8 Cr codes, fading over 25 chroma samples: the bell filter started each line from nothing. `Carrier` puts the
  carrier at rest before it (FmDemod 2a). Going on with the frequency of the first samples instead gives up to twice the noise there.
- **Streaks of one line**: dropouts, where the carrier falls to 13 % of its size (median), often on two lines of the same component, which defeats
  a median of three. `ClickRepair` takes the neighbours whose carrier is good. In still areas, samples off by more than 20 codes went from
  0.142 % to 0.020 %. Saturated colours have a weak carrier too: without sparing the lines that look like a neighbour, the figure is 0.016 %,
  but the edges of the bars of the synthetic card get mixed (squared error 167, against 163 now and 162 without any repair).
