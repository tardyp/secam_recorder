"""Runs secam-pipeline and reads the stage directories it writes."""
import subprocess
from functools import cache
from pathlib import Path

import numpy as np

from .common import ROOT, read_json


@cache
def pipeline_bin() -> Path:
    build = ["swift", "build", "-c", "release", "--product", "secam-pipeline"]
    subprocess.run(build, cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    shown = subprocess.run([*build, "--show-bin-path"], cwd=ROOT, check=True, capture_output=True, text=True)
    return Path(shown.stdout.strip()) / "secam-pipeline"


def snapshot(video: Path, out: Path, start: int, end: int, stages=None) -> None:
    command = [pipeline_bin(), "snapshot", video, "--out", out, "--frames", f"{start}:{end}"]
    subprocess.run(command + (["--stages", ",".join(stages)] if stages else []), check=True)


def frames(folder: Path) -> list[Path]:
    return sorted(folder.glob("frame-*"))


def load(frame_dir: Path) -> dict[str, dict]:
    """Short stage name -> its arrays and "meta"."""
    return {stage.name.split("-", 1)[1]: {**{a.stem: np.load(a) for a in stage.glob("*.npy")}, "meta": read_json(stage / "meta.json")}
            for stage in sorted(frame_dir.iterdir()) if (stage / "meta.json").exists()}
