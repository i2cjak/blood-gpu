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
NAME = f"q{os.getpid()}"  # for what stands for a closing compiler, see bench/gpu_busy.py
SLEEP = f"30.{os.getpid()}"
NOTE = "timing not valid: other GPU program"


def main():
    # A shell without job control starts background jobs with SIGINT ignored, and children inherit that.
    # With a handler here, they start with the default again.
    signal.signal(signal.SIGINT, signal.default_int_handler)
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
        clean["GPU_BUSY_NAME"] = NAME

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

        def free(name="gpu.lock"):
            """Whether nobody holds the lock at this moment."""
            return sp.run(["flock", "-n", d / ".local" / name, "true"]).returncode == 0

        def wait(what, test, seconds=5):
            end = time.monotonic() + seconds
            while not test():
                assert time.monotonic() < end, what
                time.sleep(0.02)

        locks = ("gpu.lock", "gpu.slot1", "gpu.slot2", "gpu.slot3")
        quiet = lambda: all(free(x) for x in locks if (d / ".local" / x).exists())

        # A compiler that still closes the card keeps the turn, though its command has returned.
        for kind in ("time", "check"):
            code = f"import ctypes, time; ctypes.CDLL(None).prctl(15, b'{NAME}-end'); open('{d}/up', 'w'); time.sleep(1.5); open('{d}/gone', 'w')"
            for f in ("up", "gone"):
                (d / f).unlink(missing_ok=True)
            r = queue(kind, "bash", "-c", f"{sys.executable} -c \"{code}\" 0<&- 1>&- 2>&- 8>&- 9>&- & until [ -e {d}/up ]; do sleep .02; done; echo x; exit 3")
            expect(f"{kind}: a compiler that is still closing", r, 3, "x\n", [])
            sp.run(["flock", d / ".local/gpu.lock", "true"], check=True, timeout=10)
            assert (d / "gone").exists(), "the turn ended before it"
            wait("locks are left", quiet)

        # One that was started without any lock: a timing waits for it, and does not start if that takes too long.
        for seconds, code, out in ((1.5, 0, "x\n"), (14, 75, "")):
            for f in ("up", "gone"):
                (d / f).unlink(missing_ok=True)
            p = sp.Popen([sys.executable, "-c", f"import ctypes, time; ctypes.CDLL(None).prctl(15, b'{NAME}-end'); open('{d}/up', 'w'); time.sleep({seconds}); open('{d}/gone', 'w')"])
            try:
                wait("not started", (d / "up").exists)
                r = queue("time", "echo", "x", strict=True)
                expect(f"a compiler without the lock closes the card for {seconds} s, strict", r, code, out, [])
                assert (d / "gone").exists() == (code == 0), "it did not wait as long as it should"
                assert ("the card is not free before the run" in r.stderr) == (code == 75), r
            finally:
                p.kill()
                p.wait()

        # A check is the command itself to whoever stops it. Nothing stays, and the turn ends with the command.
        def left():
            """Processes of this test's copy of the queue, and the command below."""
            found = []
            for p in Path("/proc").glob("[0-9]*"):
                try:
                    line = (p / "cmdline").read_bytes().split(b"\0")
                except OSError:
                    continue
                if SLEEP.encode() in line or any(x.startswith(bytes(d / "bench")) for x in line):
                    found.append((p.name, line))
            return found

        for how, code in (([], 124), (["-s", "INT"], 124), (["-s", "KILL"], None), (["-k", "1"], 124)):
            r = sp.run(["timeout", *how, "2", "bash", d / "bench/gpu.sh", "check", "sleep", SLEEP], env=clean, capture_output=True, text=True)
            # GNU timeout dies by its own KILL, others return 124 or 137.
            assert r.returncode == code if code else r.returncode in (124, 137, -signal.SIGKILL), r
            wait(f"processes are left: {left()}", lambda: not left())
            wait("locks are left", quiet)
            print("ok   timeout", *how, "around a check")

        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGKILL):
            q = sp.Popen(["bash", d / "bench/gpu.sh", "check", "sleep", SLEEP], env=clean)
            wait("not started", lambda: Path(f"/proc/{q.pid}/comm").read_text() == "sleep\n")
            q.send_signal(sig)
            assert q.wait() == -sig
            wait(f"processes are left: {left()}", lambda: not left())
            wait("locks are left", quiet)
            print(f"ok   a check ends by {sig.name}")

        # One that does not end at once keeps its turn for so long.
        (d / "up").unlink(missing_ok=True)
        code = f"import signal, time; signal.signal(15, signal.SIG_IGN); open('{d}/up', 'w'); time.sleep(3)"
        q = sp.Popen(["bash", d / "bench/gpu.sh", "check", sys.executable, "-c", code], env=clean)
        wait("not started", (d / "up").exists)
        q.terminate()
        while q.poll() is None:
            held = not free()
            assert held or q.poll() is not None, "the turn ended before the command"
            time.sleep(0.05)
        assert q.returncode == 0
        wait("locks are left", quiet)
        print("ok   a check that ignores SIGTERM keeps its turn")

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
