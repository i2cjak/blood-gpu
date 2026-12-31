"""python3 bench/gpu_busy.py: list busy programs that have the GPU open. Exit status 1 when there are any.

The GPU lock only stops those who take it. This finds the others through /proc, so it needs no
nvidia-smi and sees only programs of the same user. A program counts as busy when it uses at
least 15% of a core for a second: desktop programs keep the device open without computing.
GPU_BUSY_BELOW=PID counts only what that process started; the test of the queue uses it.
"""
from pathlib import Path
import os
import sys
import time


def users():
    """CPU ticks and parent of every process that has the CUDA memory device open."""
    found = {}
    for folder in Path("/proc").glob("[0-9]*"):
        try:
            if any(os.readlink(f).startswith("/dev/nvidia-uvm") for f in list((folder / "fd").iterdir())):
                f = (folder / "stat").read_text().rsplit(")", 1)[1].split()
                found[int(folder.name)] = int(f[11]) + int(f[12]), int(f[19])
        except (OSError, ValueError):
            pass  # It ended meanwhile, or it belongs to another user.
    return found


def below(pid, root):
    """Whether pid is root or was started by it."""
    while pid > 1:
        if pid == root:
            return True
        try:
            pid = int(Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[1])
        except (OSError, ValueError):
            return False
    return False


def busy(seconds=1.0, ignore=None, only=None):
    """(pid, percent of a core, start time, command) of the busy ones, without those started by ignore, or only those started by only."""
    hertz = os.sysconf("SC_CLK_TCK")
    start, before = time.monotonic(), users()
    time.sleep(seconds)
    after, spent = users(), time.monotonic() - start
    booted = time.time() - float(Path("/proc/uptime").read_text().split()[0])
    rows = []
    for pid, (ticks, born) in after.items():
        if pid not in before or before[pid][1] != born or (ignore and below(pid, ignore)) or (only and not below(pid, only)):
            continue
        share = 100 * (ticks - before[pid][0]) / hertz / spent
        if share < 15:
            continue
        try:
            command = Path(f"/proc/{pid}/cmdline").read_bytes().replace(b"\0", b" ").decode(errors="replace").strip()
        except OSError:
            continue
        rows.append((pid, round(share), time.strftime("%H:%M:%S", time.localtime(booted + born / hertz)), command))
    return rows


if __name__ == "__main__":
    rows = busy(only=int(os.environ.get("GPU_BUSY_BELOW", 0)))
    for pid, share, since, command in rows:
        print(f"other GPU program: {pid}, since {since}, {share}% CPU: {command[:120]}")
    sys.exit(bool(rows))
