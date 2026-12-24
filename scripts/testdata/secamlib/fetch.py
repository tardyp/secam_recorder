"""Resumable range downloads."""
import http.client
import ssl
import sys
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor, wait
from pathlib import Path

# Python 3.13 rejects the certificate authorities of some company proxies for a formal defect.
# Chains and host names are still verified.
_tls = ssl.create_default_context()
_tls.verify_flags &= ~ssl.VERIFY_X509_STRICT


def open_range(url: str, start: int, end: int):
    """Response holding bytes [start, end)."""
    request = urllib.request.Request(url, headers={"Range": f"bytes={start}-{end - 1}"})
    response = urllib.request.urlopen(request, timeout=60, context=_tls)
    if response.status != 206:
        response.close()
        raise OSError(f"HTTP {response.status} instead of 206")
    return response


def fetch_range(url: str, start: int, end: int, part: Path) -> None:
    """Completes `part` so that it holds bytes [start, end). Bytes already there are kept."""
    part.parent.mkdir(parents=True, exist_ok=True)
    delays = [5, 10, 20, 40, 80]
    while (have := part.stat().st_size if part.exists() else 0) < end - start:
        try:
            with open_range(url, start + have, end) as response, part.open("ab") as file:
                while chunk := response.read(1 << 18):
                    file.write(chunk)
            error = "connection closed early"
        except (OSError, http.client.HTTPException) as caught:
            error = str(caught)
        now = part.stat().st_size if part.exists() else 0
        if now >= end - start:
            return
        if now > have:
            delays = [5, 10, 20, 40, 80]
        if not delays:
            raise OSError(f"{url}: {error}")
        print(f"{part}: {error}, retrying", file=sys.stderr)
        time.sleep(delays.pop(0))


def run_parallel(jobs, workers: int = 4) -> list:
    """Runs the callables; raises the first error once all have finished. Ctrl-C only waits for those already started."""
    with ThreadPoolExecutor(workers) as pool:
        futures = [pool.submit(job) for job in jobs]
        try:
            wait(futures)
        except KeyboardInterrupt:
            pool.shutdown(wait=False, cancel_futures=True)
            raise
    return [future.result() for future in futures]
