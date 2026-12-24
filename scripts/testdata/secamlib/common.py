"""Paths, and the RF -> MS2107 chain shared by the scripts."""
import json
import shutil
import subprocess
import zlib
from pathlib import Path

from . import chip, tbc

ROOT = Path(__file__).resolve().parents[3]
DATA = ROOT / "test_data"
CANDIDATES, CHUNKS = DATA / "candidates", DATA / "chunks"
SLOTS = 20                  # candidate positions per source


def sources(wanted=None) -> list[dict]:
    every = json.loads((ROOT / "scripts/testdata/sources.json").read_text())
    if unknown := set(wanted or []) - {s["id"] for s in every}:
        raise SystemExit(f"unknown sources: {', '.join(sorted(unknown))}")
    return [s for s in every if not wanted or s["id"] in wanted]


def seed(source: str, index: int) -> int:
    return zlib.crc32(f"{source}-{index}".encode())


def read_json(path: Path):
    return json.loads(path.read_text())


def write_json(path: Path, value) -> None:
    """Written at once, since the presence of the file means the work is done."""
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(value, indent=1))
    temporary.replace(path)


def rf_to_video(rf: Path, out: Path, seed: int, options: dict, max_frames=None) -> int:
    """vhs-decode, then the chip. Returns the number of frames; raises ValueError if the RF is unusable."""
    work = out / "work"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    try:
        with (out / "decode.log").open("wb") as log:
            code = subprocess.run([DATA / "tools/vhs-decode", "--tape_format", "VHS", "--system", "SECAM", "--frequency", "40",
                                   "--threads", "4", rf, work / "decoded"], stdout=log, stderr=log,
                                  start_new_session=True).returncode     # Ctrl-C must not pass for unusable RF
        if code == 2 or code < 0:
            raise RuntimeError(f"vhs-decode refused its arguments or was killed ({code}), see {out / 'decode.log'}")
        if code != 0:
            raise ValueError(f"vhs-decode exited with {code}")
        if not (work / "decoded.tbc.json").exists():
            raise ValueError("vhs-decode found no picture")
        return len(chip.simulate(tbc.read_tbc(work / "decoded"), out, seed, max_frames=max_frames, **options)["frames"])
    finally:
        shutil.rmtree(work, ignore_errors=True)
