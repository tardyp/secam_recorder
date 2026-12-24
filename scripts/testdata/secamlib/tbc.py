"""Reads and writes the .tbc files of vhs-decode: one uint16 record per field, plus JSON."""
import json
from dataclasses import dataclass
from pathlib import Path

import numpy as np


@dataclass
class Tbc:
    luma: np.ndarray            # fields x lines x samples
    chroma: np.ndarray
    params: dict
    first: list[bool]           # isFirstField

    def __len__(self) -> int:
        return len(self.first)


REQUIRED = ["fieldWidth", "fieldHeight", "sampleRate", "activeVideoStart", "activeVideoEnd", "black16bIre", "white16bIre"]


def read_tbc(base: Path) -> Tbc:
    meta = json.loads(Path(f"{base}.tbc.json").read_text())
    params = meta["videoParameters"]
    for key in REQUIRED:
        if key not in params:
            raise KeyError(f"{base}.tbc.json: videoParameters.{key} is missing")
    params = {"firstActiveFieldLine": 22, "lastActiveFieldLine": 310, **params}
    shape = (params["fieldHeight"], params["fieldWidth"])
    planes = [np.memmap(f"{base}{suffix}.tbc", "<u2", "r") for suffix in ("", "_chroma")]
    count = min(len(meta["fields"]), *(len(p) // (shape[0] * shape[1]) for p in planes))
    luma, chroma = (p[:count * shape[0] * shape[1]].reshape(count, *shape) for p in planes)
    return Tbc(luma, chroma, params, [bool(f["isFirstField"]) for f in meta["fields"][:count]])


def write_tbc(base: Path, luma, chroma, params: dict, first: list[bool]) -> None:
    base.parent.mkdir(parents=True, exist_ok=True)
    np.asarray(luma, "<u2").tofile(f"{base}.tbc")
    np.asarray(chroma, "<u2").tofile(f"{base}_chroma.tbc")
    Path(f"{base}.tbc.json").write_text(json.dumps(
        {"videoParameters": params, "fields": [{"isFirstField": f} for f in first]}))
