"""python3 bench/gpu_busy.py: list busy programs that have the GPU open. Exit status 1 when there are any.

The GPU lock only stops those who take it. This finds the others through /proc, so it needs no
nvidia-smi and sees only programs of the same user. A program counts as busy when it uses at
least 15% of a core for a second: desktop programs keep the device open without computing.
With --settle it waits until the compilers that are closing the card now have ended, ten seconds at most.
With --hold PID it first waits until that process has ended. It keeps the locks it was started with for so long.
GPU_BUSY_BELOW=PID counts only what that process started; the test of the queue uses it.
GPU_BUSY_NAME=x looks for x-work and x-end in place of blood-gpu-work and blood-gpu-end, so that test
neither meets real compilers nor holds up anyone's timing.
"""
from pathlib import Path
import os
import select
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


def closing():
    """Compilers whose command has returned, or that were killed, while the driver still closes the card. See src/quick.cuh.

    The kernel drops their files and command line first, so users() misses them."""
    prefix, found = os.environ.get("GPU_BUSY_NAME", "blood-gpu"), []
    for folder in Path("/proc").glob("[0-9]*"):
        try:
            name, rest = (folder / "stat").read_text().split("(", 1)[1].rsplit(")", 1)
            if name not in (f"{prefix}-work", f"{prefix}-end"):
                continue
            rest = rest.split()
            if rest[0] in "ZX" and int(rest[17]) <= 1:
                continue  # It holds nothing and only waits to be collected.
            if name == f"{prefix}-end" or not (folder / "cmdline").read_bytes():
                found.append(int(folder.name))
        except (OSError, ValueError):
            pass
    return found


def settle(seconds=10):
    """Whether those that are closing the card now end in time. Later ones are not waited for."""
    left, end = set(closing()), time.monotonic() + seconds
    while left and time.monotonic() < end:
        time.sleep(0.01)
        left &= set(closing())
    return left


def hold(pid):
    try:
        f = os.pidfd_open(pid)
    except ProcessLookupError:
        return  # It has ended already.
    select.select([f], [], [])
    os.close(f)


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
    if sys.argv[1:2] == ["--hold"]:
        hold(int(sys.argv[2]))
    if sys.argv[1:2] in (["--settle"], ["--hold"]):
        left = settle()
        if left:
            print("the card is not free: compiler still closing it:", *sorted(left))
        sys.exit(bool(left))
    rows = busy(only=int(os.environ.get("GPU_BUSY_BELOW", 0)))
    for pid, share, since, command in rows:
        print(f"other GPU program: {pid}, since {since}, {share}% CPU: {command[:120]}")
    sys.exit(bool(rows))
