"""python3 tests/gpu_queue.py

Check the notice about other GPU programs in a copy of the queue with its own lock. It compiles
nothing and counts only programs it started itself, so it needs no turn on the GPU.
"""
import os
from pathlib import Path
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
SPIN = "import os\nf = os.open('/dev/nvidia-uvm', os.O_RDONLY)\nwhile True: pass"
IDLE = "import os, time\nf = os.open('/dev/nvidia-uvm', os.O_RDONLY)\ntime.sleep(60)"
NOTE = "timing not valid: other GPU program"


def main():
    (ROOT / "build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as d:
        d = Path(d)
        (d / "bench").mkdir()
        (d / ".local").mkdir()
        for name in ("gpu.sh", "gpu_busy.py"):
            shutil.copy(ROOT / "bench" / name, d / "bench")
        sp.run(["git", "init", "-q", d], check=True)
        clean = {k: v for k, v in os.environ.items() if k not in ("BLOOD_GPU_LOCKED", "GPU_STRICT")}
        clean["GPU_BUSY_BELOW"] = str(os.getpid())

        def queue(kind, *cmd, strict=False, **more):
            env = clean | ({"GPU_STRICT": "1"} if strict else {})
            return sp.run(["bash", d / "bench/gpu.sh", kind, *cmd], env=env, capture_output=True, text=True, **more)

        def expect(what, r, code, out, notes):
            seen = [x.removeprefix(NOTE).strip() for x in r.stderr.splitlines() if x.startswith(NOTE)]
            assert (r.returncode, r.stdout, seen) == (code, out, notes), (what, r)
            print("ok  ", what)

        both = ["before the run", "after the run"]
        expect("nobody else", queue("time", "echo", "x"), 0, "x\n", [])
        expect("nobody else, strict", queue("time", "echo", "x", strict=True), 0, "x\n", [])
        expect("the command's own code", queue("time", "bash", "-c", "exit 3"), 3, "", [])
        expect("standard input", queue("time", "cat", input="abc"), 0, "abc", [])

        p = sp.Popen([sys.executable, "-c", IDLE])
        try:
            time.sleep(0.5)
            expect("an idle program with the device open", queue("time", "echo", "x", strict=True), 0, "x\n", [])
        finally:
            p.kill()
            p.wait()

        p = sp.Popen([sys.executable, "-c", SPIN])
        try:
            time.sleep(0.5)
            r = queue("time", "echo", "x")
            expect("a busy program", r, 0, "x\n", both)
            assert f"other GPU program: {p.pid}, since " in r.stderr, r
            expect("a busy program, strict", queue("time", "echo", "x", strict=True), 75, "", both[:1])
            expect("a busy program, the command fails", queue("time", "bash", "-c", "exit 3"), 3, "", both)
            expect("a check does not look", queue("check", "echo", "x", strict=True), 0, "x\n", [])
            assert p.poll() is None
        finally:
            p.kill()
            p.wait()

        # One that starts during the run.
        for strict, code in ((False, 0), (True, 75)):
            (d / "go").unlink(missing_ok=True)
            env = clean | ({"GPU_STRICT": "1"} if strict else {})
            q = sp.Popen(["bash", d / "bench/gpu.sh", "time", "bash", "-c", f"touch {d}/go; sleep 1"], env=env, stderr=sp.PIPE, text=True)
            while not (d / "go").exists():
                time.sleep(0.02)
            p = sp.Popen([sys.executable, "-c", SPIN])
            err = q.communicate()[1]
            p.kill()
            p.wait()
            assert q.returncode == code and "after the run" in err and "before the run" not in err, (q.returncode, err)
            print("ok   a program that starts during the run, strict", strict)

        # Whoever ends the queue's shell ends the command too, and the next one gets its turn.
        for sig in (signal.SIGTERM, signal.SIGKILL):
            q = sp.Popen(["bash", d / "bench/gpu.sh", "time", "bash", "-c", f"echo $$ > {d}/pid; exec sleep 60"], env=clean)
            (d / "pid").unlink(missing_ok=True)
            while not (d / "pid").exists() or not (d / "pid").read_text().strip():
                time.sleep(0.05)
            q.send_signal(sig)
            q.wait()
            expect(f"the queue goes on after {sig.name}", queue("time", "echo", "x", timeout=20), 0, "x\n", [])
            assert not Path(f"/proc/{(d / 'pid').read_text().strip()}").exists()
    print("gpu_queue: all as expected")


if __name__ == "__main__":
    main()
