"""Reads and writes the results of the decoding stages, laid out as by secam-pipeline."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

from metrics import CODES

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testdata"))
from secamlib.snapshots import frames, load, pipeline_bin, snapshot  # noqa: E402, F401

FOLDERS = {folder.split("-", 1)[1]: folder for folder in
           ("00-input", "10-field-lines", "20-luma", "30-bell", "40-discriminator", "50-tracking", "55-carrier", "60-colour", "70-repair", "80-output")}
TYPES = {"f": "<f4", "u": "|u1", "i": "<i4"}


def write(out_frame_dir: Path, stage: str, arrays: dict, meta: dict) -> None:
    """Replaces a stage of a frame. `stage` is a short name, or a full one ("75-fusion") for a new stage."""
    out_frame_dir = Path(out_frame_dir)
    folder = out_frame_dir / FOLDERS.get(stage, stage)
    folder.mkdir(parents=True, exist_ok=True)
    for name, array in arrays.items():
        array = np.asarray(array)
        np.save(folder / f"{name}.npy", np.ascontiguousarray(array, TYPES[array.dtype.kind]))
    meta = {**meta, "stage": folder.name, "frame": int(out_frame_dir.name.removeprefix("frame-"))}
    (folder / "meta.json").write_text(json.dumps(meta, indent=1, sort_keys=True))
    if folder.name in FOLDERS.values():
        subprocess.run([pipeline_bin(), "preview", out_frame_dir], check=True)


def restore(looks, filters: str) -> list[tuple[np.ndarray, np.ndarray]]:
    """Luma and colour of successive looks (see filters.py) after the filters of the application."""
    with tempfile.TemporaryDirectory() as folder:
        for f in looks:
            for stage, name, array, meta in (("luma", "luma", f.luma, {}), ("repair", "clean", f.colour / CODES, {}),
                                             ("tracking", None, None, {"dbParity": f.parity}), ("field-lines", None, None, {"phase": 0})):
                path = Path(folder, "in", f"frame-{f.number:06d}", FOLDERS[stage])
                path.mkdir(parents=True)
                if name:
                    np.save(path / f"{name}.npy", np.ascontiguousarray(array, "<f4"))
                (path / "meta.json").write_text(json.dumps(meta))
        subprocess.run([pipeline_bin(), "restore", f"{folder}/in", "--out", f"{folder}/out", "--filters", filters], check=True)
        results = [load(f) for f in frames(Path(folder, "out"))]
    return [(r["luma"]["luma"], r["repair"]["clean"] * CODES) for r in results]


def restore_folder(folder: Path, looks, filters: str) -> list:
    """The looks of a folder of test_data/research after the filters of the application, `halos` included."""
    with tempfile.TemporaryDirectory() as out:
        subprocess.run([pipeline_bin(), "restore", folder, "--out", out, "--filters", filters], check=True)
        return [f.with_colour((load(Path(out, f"frame-{f.number:06d}"))["repair"]["clean"] * CODES).astype(np.float32)) for f in looks]


def is_db(tracking: dict) -> np.ndarray:
    """Whether each field line carries Db."""
    return np.arange(len(tracking["meta"]["sign"])) % 2 == tracking["meta"]["dbParity"]


def sign_rows(tracking: dict) -> np.ndarray:
    """Row of "bell" and "discriminator" chosen by the tracker for each field line."""
    lines = np.arange(len(tracking["meta"]["sign"]))
    return np.where(is_db(tracking) == (np.array(tracking["meta"]["sign"]) > 0), lines, lines + len(lines))
