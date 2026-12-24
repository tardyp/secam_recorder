#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Writes test_data/research/deck: the stages of the decoder for the RF chunks, as a real SECAM deck would have played them.

A deck records the chroma, divided by 4, through a filter that raises the sidebands, and undoes it on playback before its limiter with
a bell centred on 1.0715 MHz (LA7337 data sheet: -11 dB at 950 kHz and 1.2 MHz). vhs-decode lacks the latter, which leaves coloured
halos after edges and 2 to 4 times the noise power. This runs a copy of vhs-decode with the bell added.
"""
import re
import shutil
import subprocess

import measure
import stages
from secamlib import chip, tbc
from secamlib.common import CHUNKS, DATA, ROOT, seed

DECK = DATA / "research" / "deck"
VENV = DATA / "tools" / "vhs-deck"
FRAMES = 50, 82
PLAIN = "    analytic = sps.hilbert(filtered, N=n_fft)[: len(filtered)]\n    envelope"
WITH_BELL = """    freqs = sps_fft.fftfreq(n_fft, 1 / samp_rate)
    detune = np.maximum(freqs, 2e5) / 1.0715e6
    detune = detune - 1 / detune
    bell = np.where(freqs > 2e5, (1 + 1.26j * detune) / (1 + 16j * detune), 0)
    analytic = sps_fft.ifft(2 * sps_fft.fft(filtered, n_fft) * bell)[: len(filtered)]
    envelope"""


def install() -> None:
    if (VENV / "ready").exists():
        return
    commit = re.search(r"commit=(\w+)", (ROOT / "scripts/testdata/install_tools.sh").read_text())[1]
    subprocess.run(["uv", "venv", "--clear", "--python", "3.12", VENV], check=True)
    subprocess.run(["uv", "pip", "install", "--python", VENV, f"git+https://github.com/oyvindln/vhs-decode@{commit}"], check=True)
    source, = VENV.glob("lib/python*/site-packages/vhsdecode/chroma.py")
    text = source.read_text()
    if text.count(PLAIN) != 1:
        raise SystemExit(f"{source} is not as expected")
    source.write_text(text.replace(PLAIN, WITH_BELL))
    (VENV / "ready").touch()


def play(chunk: str) -> None:
    out, work = DECK / chunk, DATA / "work" / f"deck-{chunk}"
    if out.exists():
        return
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    with (work / "decode.log").open("wb") as log:
        subprocess.run([VENV / "bin/python", VENV / "bin/decode.py", "vhs", "--tape_format", "VHS", "--system", "SECAM", "--frequency", "40",
                        "--threads", "4", "--length", str(FRAMES[1] + 8), CHUNKS / chunk / "rf.flac", work / "decoded"],
                       stdout=log, stderr=log, check=True)
    source, index = chunk.rsplit("-c", 1)
    chip.simulate(tbc.read_tbc(work / "decoded"), work, seed(source, int(index)))
    stages.snapshot(work / "video.yuv", work / "stages", *FRAMES, measure.STAGES)
    out.parent.mkdir(parents=True, exist_ok=True)
    (work / "stages").rename(out)
    shutil.rmtree(work)


if __name__ == "__main__":
    install()
    for rf in sorted(CHUNKS.glob("*/rf.flac")):
        play(rf.parent.name)
        print(rf.parent.name, flush=True)
