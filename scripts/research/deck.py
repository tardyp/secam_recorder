#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Writes test_data/research/deck: the stages of the decoder for the RF chunks, as a real SECAM deck would have played them.

A deck records the chroma, divided by 4, through a filter that raises the sidebands, and undoes it on playback before its limiter with
a bell centred on 1.0715 MHz (LA7337 data sheet: -11 dB at 950 kHz and 1.2 MHz). vhs-decode lacks the latter, which leaves coloured
halos after edges and much more noise. After multiplying by 4, a deck restores the pre-emphasis of the broadcast with a filter, whereas
vhs-decode only gives the carrier the amplitude of this filter: colour is then about 1 us late in a receiver, with slow edges.
This runs a copy of vhs-decode with both filters, as --secam_deck_bell of github.com/tardyp/vhs-decoder-rs does.

test_data/research/deck-halos is the same without the bell: a deck that would leave halos.
"""
import os
import re
import shutil
import subprocess

import measure
import stages
from secamlib import chip, tbc
from secamlib.common import CHUNKS, DATA, ROOT, seed

DECKS = {"deck": {}, "deck-halos": {"NO_DECK_BELL": "1"}}      # environment of vhs-decode
VENV = DATA / "tools" / "vhs-deck"
FRAMES = 50, 82
PLAIN = "    _secam_method_diagnostic(field, chroma, linesout, outwidth)\n"
# Before vhs-decode replaces the blanking by a clean carrier: that one never had the pre-emphasis, and the bell would ring into the picture.
WITH_BELL = PLAIN + """
    import os
    size = sps_fft.next_fast_len(len(chroma), real=True)
    freqs = np.maximum(sps_fft.rfftfreq(size, 1 / field.rf.chroma_afc.true_samp_rate), 2e5)
    detune = freqs / 1.0715e6 - 1.0715e6 / freqs
    bell = np.where(freqs > 2e5, (1 + 1.26j * detune) / (1 + 16j * detune), 0)
    if "NO_DECK_BELL" not in os.environ:
        chroma = sps_fft.irfft(sps_fft.rfft(chroma, size) * bell, size)[: len(chroma)].astype(chroma.dtype)
"""
AMPLITUDE = "    gain = secam_bell_gain(inst_freq)\n"
EVEN = "    gain = 1.0\n"
FINAL = """    # Block-anchored final band-pass (same band as ME-SECAM).
    uphet = sosfiltfilt_rust(field.rf.Filters["FChromaFinal"], uphet)
"""
WITH_EMPHASIS = FINAL + """
    detune = freqs / 4.286e6 - 4.286e6 / freqs
    emphasis = np.where(freqs > 2e5, (1 + 16j * detune) / (1 + 1.26j * detune), 0)
    uphet = sps_fft.irfft(sps_fft.rfft(uphet, size) * emphasis, size)[: len(uphet)].astype(uphet.dtype)
"""
CHANGES = [(PLAIN, WITH_BELL), (AMPLITUDE, EVEN), (FINAL, WITH_EMPHASIS)]


def install() -> None:
    ready = VENV / "ready"                      # holds the change made
    if ready.exists() and ready.read_text() == repr(CHANGES):
        return
    for deck in DECKS:
        shutil.rmtree(DATA / "research" / deck, ignore_errors=True)     # comes from another change
    commit = re.search(r"commit=(\w+)", (ROOT / "scripts/testdata/install_tools.sh").read_text())[1]
    subprocess.run(["uv", "venv", "--clear", "--python", "3.12", VENV], check=True)
    subprocess.run(["uv", "pip", "install", "--python", VENV, f"git+https://github.com/oyvindln/vhs-decode@{commit}"], check=True)
    source, = VENV.glob("lib/python*/site-packages/vhsdecode/chroma.py")
    text = source.read_text()
    for old, new in CHANGES:
        if text.count(old) != 1:
            raise SystemExit(f"{source} is not as expected")
        text = text.replace(old, new)
    source.write_text(text)
    ready.write_text(repr(CHANGES))


def play(chunk: str, deck: str) -> None:
    out, work = DATA / "research" / deck / chunk, DATA / "work" / f"{deck}-{chunk}"
    if out.exists():
        return
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    with (work / "decode.log").open("wb") as log:
        subprocess.run([VENV / "bin/python", VENV / "bin/decode.py", "vhs", "--tape_format", "VHS", "--system", "SECAM", "--frequency", "40",
                        "--threads", "4", "--length", str(FRAMES[1] + 8), CHUNKS / chunk / "rf.flac", work / "decoded"],
                       stdout=log, stderr=log, check=True, env={**os.environ, **DECKS[deck]})
    source, index = chunk.rsplit("-c", 1)
    chip.simulate(tbc.read_tbc(work / "decoded"), work, seed(source, int(index)))
    stages.snapshot(work / "video.yuv", work / "stages", *FRAMES, measure.STAGES)
    out.parent.mkdir(parents=True, exist_ok=True)
    (work / "stages").rename(out)
    shutil.rmtree(work)


if __name__ == "__main__":
    install()
    for rf in sorted(CHUNKS.glob("*/rf.flac")):
        for deck in DECKS:
            play(rf.parent.name, deck)
            print(deck, rf.parent.name, flush=True)
