#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=2", "scipy>=1.13", "pillow>=10"]
# ///
"""Writes the synthetic chunks: a SECAM test card through the chip model, with its expected picture."""
import shutil

from secamlib import card, chip, tbc
from secamlib.common import CHUNKS, DATA

for seed, (name, cnr) in enumerate([("clean", None), ("cnr26", 26), ("cnr20", 20)], 1):
    out, work = CHUNKS / f"synthetic-{name}", DATA / "work" / f"synthetic-{name}"
    if (out / "truth.yuv").exists():
        continue
    card.encode(work / "decoded", seed, cnr)
    sim = chip.simulate(tbc.read_tbc(work / "decoded"), out, seed, fixed_phase=0.35, field_switch_prob=0, slip_prob=0,
                        slips=[(3, 150)], is_db=card.is_db)
    card.write_truth(out / "truth.yuv", sim)
    shutil.rmtree(work)
    print(out)
