"""Random access into a remote FLAC file: cut at any byte, resynchronise, decode with ffmpeg."""
import json
import re
import subprocess
import tempfile
from pathlib import Path

import numpy as np

from .fetch import open_range


def read_header(url: str, cache: Path) -> tuple[bytes, dict]:
    """Returns a minimal FLAC header, and {"audio_start", "size"}. Cached in `cache`."""
    header_path, info_path = cache / "header.bin", cache / "source.json"
    if header_path.exists() and info_path.exists():
        return header_path.read_bytes(), json.loads(info_path.read_text())
    with open_range(url, 0, 65536) as response:
        size = int(re.search(r"/(\d+)$", response.headers["Content-Range"]).group(1))
        data = response.read()
    if data[:4] != b"fLaC":
        raise ValueError(f"{url} is not a FLAC file")
    position, last, info = 4, False, None
    while not last:
        if position + 4 > len(data):        # a large seek table or picture
            with open_range(url, len(data), position + 65536) as response:
                data += response.read()
        last, kind = bool(data[position] & 0x80), data[position] & 0x7F
        length = int.from_bytes(data[position + 1:position + 4], "big")
        if kind == 0:
            info = bytearray(data[position + 4:position + 4 + length])
        position += 4 + length
    # The total sample count (36 bits from bit 108) and the MD5 do not apply to an excerpt.
    info[13] &= 0xF0
    info[14:18] = bytes(4)
    info[18:34] = bytes(16)
    header = b"fLaC" + bytes([0x80]) + len(info).to_bytes(3, "big") + bytes(info)
    source = {"url": url, "audio_start": position, "size": size}
    cache.mkdir(parents=True, exist_ok=True)
    header_path.write_bytes(header)
    info_path.write_text(json.dumps(source, indent=1))
    return header, source


def _crc8(data: bytes) -> int:
    crc = 0
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc << 1 ^ 0x07 if crc & 0x80 else crc << 1) & 0xFF
    return crc


def find_frame_start(buf: bytes) -> int:
    """First offset holding a FLAC frame header whose CRC-8 matches."""
    i = -1
    while (i := buf.find(b"\xff", i + 1)) >= 0 and i + 16 < len(buf):
        if buf[i + 1] not in (0xF8, 0xF9):
            continue
        block, rate = buf[i + 2] >> 4, buf[i + 2] & 15
        if block == 0 or rate == 15 or buf[i + 3] >> 4 > 10 or buf[i + 3] & 1:
            continue
        lead = buf[i + 4]
        ones = 8 - (lead ^ 0xFF).bit_length()
        if ones == 1 or ones == 8:
            continue
        end = i + 4 + max(ones, 1)
        end += {6: 1, 7: 2}.get(block, 0) + {12: 1, 13: 2, 14: 2}.get(rate, 0)
        if _crc8(buf[i:end]) == buf[end]:
            return i
    raise ValueError("no FLAC frame found")


def decode_s16(header: bytes, body: bytes | memoryview) -> np.ndarray:
    """Samples of an excerpt. The last frame is normally cut, so ffmpeg's exit code is ignored."""
    start = find_frame_start(bytes(body[:1 << 20]))
    with tempfile.NamedTemporaryFile(suffix=".flac") as file:
        file.write(header)
        file.write(memoryview(body)[start:])
        file.flush()
        result = subprocess.run(["ffmpeg", "-v", "error", "-f", "flac", "-i", file.name, "-f", "s16le", "-"],
                                capture_output=True)
    if not result.stdout:
        raise ValueError(f"ffmpeg decoded nothing: {result.stderr.decode()[-500:]}")
    return np.frombuffer(result.stdout, "<i2")


def write_flac(samples: np.ndarray, path: Path) -> None:
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", "40000", "-ac", "1", "-i", "-",
                    "-c:a", "flac", "-compression_level", "5", str(path)],
                   input=memoryview(np.ascontiguousarray(samples, "<i2")).cast("B"), check=True)
