"""One command that says whether a build is still correct and still fast.

The candidate and a baseline built from the revision in baseline.json compile the same
input in alternation inside the same minute, so host and GPU noise reaches both. While the
95% confidence interval of the paired slowdown contains the allowed slack, more rounds run.
The median then decides. Exit status: 0 pass, 1 regression or wrong output, 2 cannot judge,
because another program computed on the card. Correctness failures are 1 either way.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import contextlib
from collections import Counter
import fcntl
import json
import os
from pathlib import Path
import random
import shutil
import statistics
import subprocess as sp
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "bench"), str(ROOT / "tests")]
import feature_fuzz  # noqa: E402
import gpu_busy  # noqa: E402
import run as B  # noqa: E402
import verify as V  # noqa: E402

BUILD = ROOT / "build"
LIMITS = json.loads((ROOT / "bench/baseline.json").read_text())
NVCC = ROOT / ".local/sdk/nvidia/cu13/bin/nvcc"


@contextlib.contextmanager
def alone():
    """The `time` side of bench/gpu.sh, for a block of this process."""
    if os.environ.get("BLOOD_GPU_LOCKED"):
        yield
        return
    with open(ROOT / ".local/gpu.lock", "a") as lock:
        with open(ROOT / ".local/gpu.turn", "w") as turn:
            fcntl.flock(turn, fcntl.LOCK_EX)
            fcntl.flock(lock, fcntl.LOCK_EX)
        os.environ["BLOOD_GPU_LOCKED"] = "1"
        try:
            yield
        finally:
            del os.environ["BLOOD_GPU_LOCKED"]


def judge_features(path, code, out):
    """Totals and problems from a feature_fuzz report. Known gaps count but do not fail."""
    rows = [json.loads(x) for x in path.read_text().splitlines()] if path.exists() else []
    seen = Counter((r["name"], r["mode"]) for r in rows)
    want = Counter((name, mode) for name, _, _ in feature_fuzz.cases(1) for mode in ("dev", "release"))
    wrong = []
    if seen != want:
        wrong.append(f"incomplete report: {len(rows)} of {sum(want.values())} comparisons")
    if code not in (0, 1) or any(x.startswith("Traceback") for x in out):
        wrong += [f"fuzzer ended abnormally, exit {code}", *out[-3:]]
    for r in rows:
        known = r["result"] in ("match", "both-reject") or (r["result"] == "missing" and r["name"] in LIMITS["known_missing"])
        if r["result"] == "runtime-diff" and r["name"] in LIMITS["known_trace_difference"]:
            # CPU Blood adds a source line and an address-dependent backtrace to stderr.
            cpu, gpu = r["cpu"], r["gpu"]
            known = all(cpu[k] == gpu[k] for k in ("exit", "stdout", "trap")) and gpu["exit"] == 101 and gpu["trap"] == "division_by_zero"
        if not known:
            wrong.append(f"{r['name']} {r['mode']}: {r['result']} {r.get('error', '')}".strip())
    return dict(Counter(r["result"] for r in rows)), wrong


def correctness(candidate):
    """Fixtures in both CPU modes, paired feature mutants, then random token mutants."""
    failed = []

    def check(label, *cmd):
        p = sp.run(["bench/gpu.sh", "check", sys.executable, *map(str, cmd)], cwd=ROOT, stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
        return label, p.returncode, p.stdout.splitlines()

    def report(label, bad, detail):
        print(f"{'FAIL' if bad else 'ok  '} {label}", flush=True)
        if bad:
            print("\n".join("     " + x for x in detail), flush=True)
            failed.append(label)

    placed = sp.run([sys.executable, "tests/placement.py", candidate], cwd=ROOT, stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
    report("busiest helpers side by side", placed.returncode, placed.stdout.splitlines()[-8:])
    path = BUILD / "fuzz/features-1.jsonl"
    path.unlink(missing_ok=True)
    # gpu.sh lets three checks share the card, so the fourth waits for the first to end.
    with ThreadPoolExecutor(4) as pool:
        fixtures, mutants, paired, separators = [pool.submit(check, *c) for c in (
            ("fixtures, --dev and --release", "verify.py", "--llvm", "--gpu", candidate, "--json", BUILD / "verify.json"),
            ("random mutants", "tests/fuzz.py", "--gpu", candidate, "--count", 300, "--oracle", 48),
            ("feature mutants", "tests/fuzz.py", "--gpu", candidate, "--features"),
            ("separators", "tests/separators.py", "--gpu", candidate))]
    label, code, out = fixtures.result()
    report(label, code, [x for x in out if x.startswith("FAIL ")] or out[-8:])
    label, code, out = mutants.result()
    report(label, code, out[-8:])
    if not code:
        print("\n".join("     " + x for x in out if x.startswith("known gap") or "compared:" in x), flush=True)
    label, code, out = separators.result()
    report(label, code, out[-12:])
    label, code, out = paired.result()
    totals, wrong = judge_features(path, code, out)
    report(f"{label} {totals}", wrong, wrong)
    return failed


def baseline_binary(rev):
    # Shared by all worktrees, since the compiler takes minutes to build.
    folder = ROOT / ".local/gate" / rev
    exe = folder / "build/blood-gpu"
    folder.parent.mkdir(exist_ok=True)
    with open(folder.parent / f"{rev}.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not exe.exists():
            print(f"building baseline {rev}", flush=True)
            shutil.rmtree(folder, ignore_errors=True)
            folder.mkdir()
            tar = sp.run(["git", "archive", rev, "src", "Makefile"], cwd=ROOT, check=True, capture_output=True).stdout
            sp.run(["tar", "x", "-C", folder], input=tar, check=True)
            sp.run(["make", "-j2", f"NVCC={NVCC}", "build/blood-gpu"], cwd=folder, check=True, stdout=sp.DEVNULL)
    return exe


class Watch:
    """Samples what else computes on the card. gpu.lock only stops those who take it."""

    def __enter__(self):
        self.peak, self.stop = {}, threading.Event()
        self.thread = threading.Thread(target=self.sample, daemon=True)
        self.thread.start()
        return self

    def sample(self):
        me = str(os.getpid())
        while not self.stop.is_set():
            # nvidia-smi says nothing when its version differs from the kernel module's, so /proc is read too.
            for _, share, _, command in gpu_busy.busy(ignore=os.getpid()):
                name = command.split()[0].rsplit("/", 1)[-1] if command else "?"
                self.peak[name] = max(self.peak.get(name, 0), share)
            out = sp.run(["nvidia-smi", "pmon", "-c", "1"], capture_output=True, text=True).stdout
            for line in out.splitlines():
                f = line.split()
                if len(f) < 5 or f[0] == "#" or f[2] != "C" or not f[3].isdigit() or int(f[3]) < 5:
                    continue
                with contextlib.suppress(OSError):
                    # Our servers are direct children.
                    if Path(f"/proc/{f[1]}/stat").read_text().rsplit(")", 1)[1].split()[1] != me:
                        self.peak[f[-1]] = max(self.peak.get(f[-1], 0), int(f[3]))
            self.stop.wait(3)

    def __exit__(self, *_):
        self.stop.set()
        self.thread.join()


BROKEN = "compiler failed"


def unique(pairs):
    """A JSON object. json.loads keeps only the last of two equal keys, which would hide a stage's time."""
    names = [k for k, _ in pairs]
    if len(set(names)) < len(names):
        raise ValueError(f"the profile has a stage twice: {names}")
    return dict(pairs)


class Server:
    def __init__(self, exe, *options):
        self.err = tempfile.TemporaryFile("w+", dir=BUILD)
        self.p = sp.Popen([str(exe), "--profile", *options, "--server"], text=True, stdin=sp.PIPE, stdout=sp.PIPE, stderr=self.err)
        self.seen = 0

    def compile(self, out, files):
        """Wall milliseconds and device stages, or None and the diagnostic when rejected."""
        start = time.perf_counter_ns()
        try:
            self.p.stdin.write("\t".join(map(str, [out, *files])) + "\n")
            self.p.stdin.flush()
            reply = self.p.stdout.readline()
        except BrokenPipeError:
            reply = ""
        wall = (time.perf_counter_ns() - start) / 1e6
        self.err.seek(self.seen)
        text = self.err.read()
        self.seen = self.err.tell()
        # 1 is a rejected program. Anything else is the compiler's own failure.
        if reply.strip() not in ("0", "1"):
            return None, f"{BROKEN} ({reply.strip() or 'server died'}): {text.strip()[-200:]}"
        if int(reply):
            return None, text.strip()
        return wall, json.loads(text.splitlines()[-1], object_pairs_hook=unique)["device_ms"]

    def close(self):
        self.p.stdin.close()
        self.p.wait(30)


LAUNCH = 5
LIBRARY = "--std", str(V.library())


def slowdown(new, old, launch=1):
    """Median paired ratio with a bootstrap 95% interval.

    Pairs from one server launch share its luck, so whole launches are resampled."""
    ratios = [a / b for a, b in zip(new, old)]
    groups = [ratios[i:i + launch] for i in range(0, len(ratios), launch)]
    rng = random.Random(0)
    meds = sorted(statistics.median(sum(rng.choices(groups, k=len(groups)), [])) for _ in range(1000))
    return dict(ratio=round(statistics.median(ratios), 4), low=round(meds[24], 4), high=round(meds[975], 4))


def best(rounds):
    """The fastest round of each launch, because other work on the host only ever adds wall time.

    Tried on 60 launches of identical binaries at load 27, drawing 24 at a time: the median of all
    rounds passed 1.1x in 9% of the draws and missed 23% of the slowdowns by 15%. This did neither."""
    return [min(rounds[i:i + LAUNCH]) for i in range(0, len(rounds), LAUNCH)]


def unsettled(cost, slack, delta, floor):
    """More rounds could still change the verdict."""
    return cost["low"] <= slack < cost["high"] and delta > floor / 2


def interval(cost):
    return f"{cost['ratio']:.3f}x [{cost['low']:.3f}, {cost['high']:.3f}]"


MOST_ROUNDS = 120


def arrays(functions, blocks):
    """Every function copies local arrays, which needs no ownership check."""
    files = {}
    for i in range(functions):
        body = "".join(f"    let v{j}: [u64; 3] = [x, {i + j}, {j}]\n    let w{j} = v{j}\n    s += w{j}[{j % 3}]\n" for j in range(blocks))
        name = f"m{i // 32}.blood"
        files[name] = files.get(name, "") + f"fn g{i}(x: u64) -> u64 {{\n    let s: u64 = 0\n{body}    s\n}}\n"
    calls = "".join(f"    t += g{i}({i % 7})\n" for i in range(0, functions, functions // 32))
    files["main.blood"] = f"pub fn main() -> u8 {{\n    let t: u64 = 0\n{calls}    (t % 251).to_u8()\n}}\n"
    return {name: text.encode() for name, text in files.items()}


def defaults(functions, lines):
    """Every function leaves out one field that has a default."""
    body = "".join(f"    s += x + {j}\n    s = s ^ {j + 1}\n" for j in range(lines))
    files = {}
    for i in range(functions):
        name = f"m{i // 64}.blood"
        files[name] = files.get(name, "") + f"fn g{i}(x: u64) -> u64 {{\n    let p = P {{ a: x }}\n    let s: u64 = p.b\n{body}    s\n}}\n"
    calls = "".join(f"    t += g{i}({i % 7})\n" for i in range(0, functions, functions // 32))
    files["main.blood"] = ("struct P { a: u64, b: u64 = 5 }\npub fn main() -> u8 {\n    let t: u64 = 0\n"
                           f"{calls}    (t % 251).to_u8()\n}}\n")
    return {name: text.encode() for name, text in files.items()}


def bounds(functions, calls):
    """Every call passes type arguments that a Copy bound checks: a number, a struct, a tuple and a generic struct."""
    files = {"types.blood": "@derive(Copy)\nstruct P { a: u64, b: u64 }\n@derive(Copy)\nstruct G<A, B> { a: A, b: Option<B>, c: (A, B) }\n"
             "fn one<T: std.Copy>(x: T, n: u64) -> u64 { n }\nfn two<T: std.Copy, U: std.Copy>(x: T, y: U, n: u64) -> u64 { n + 1 }\n"}
    for i in range(functions):
        body = "".join(f"    s += one(x, {j}) + one(p, {i}) + two(p, (x, p), {j}) + two(g, x, {i + j})\n" for j in range(calls))
        name = f"m{i // 32}.blood"
        files[name] = files.get(name, "") + (f"fn g{i}(x: u64) -> u64 {{\n    let s: u64 = 0\n    let p = P {{ a: x, b: {i} }}\n"
                                             f"    let g: G<P, u64> = G {{ a: p, b: .Some(x), c: (p, x) }}\n{body}    s\n}}\n")
    calls = "".join(f"    t += g{i}({i % 7})\n" for i in range(0, functions, functions // 32))
    files["main.blood"] = f"pub fn main() -> u8 {{\n    let t: u64 = 0\n{calls}    (t % 251).to_u8()\n}}\n"
    return {name: text.encode() for name, text in files.items()}


def workloads(quick):
    yield "tree-8192", B.generate_tree(13, 32)[0]
    yield "rich-1024", B.generate_rich(32, 32)
    if quick:
        return
    yield "tree-32768", B.generate_tree(15, 32)[0]
    yield "tree-1024", B.generate_tree(10, 16)[0]
    yield "rich-256", B.generate_rich(16, 16)
    large = ROOT / "tests/large.blood"
    yield "arrays-1024", arrays(1024, 12)
    yield "arrays-8192", arrays(8192, 4)
    yield "large-1fn", {large.name: large.read_bytes()}


def later():
    """Programs the first baseline cannot compile yet, measured against library_revision."""
    yield "defaults-1024", defaults(1024, 40)


def copying():
    """Measured against copy_revision: library_revision copies only the address of a struct in a
    generic call, so writing to the copy changes the original, and its times are too low."""
    yield "bounds-1024", bounds(1024, 8)


def with_library():
    """The library's own compile happens at server start, outside these requests."""
    push = ROOT / "tests/with_std/vec_push.blood"
    yield "std-vec-push", {push.name: push.read_bytes()}
    yield "std-unused", {"main.blood": b"pub fn main() -> u8 { 3 }\n"}


def features():
    for block in (ROOT / "bench/features.blood").read_text().split("//# ")[1:]:
        name, source = block.split("\n", 1)
        yield name, source


def feature_cost(candidate, rounds):
    """Time rich-1024 with and without one use of each construct, on the candidate alone.

    The baseline cannot compile newer syntax, so only this sees a construct that slows
    every program containing it."""
    rows, bad, refused = [], [], []
    med = statistics.median
    # One server for each side: a server remembers which lexer its last program needed.
    servers = [Server(candidate), Server(candidate)]
    order = [0, 1]
    with tempfile.TemporaryDirectory(dir=BUILD) as work:
        folder = Path(work)
        files = V.package(folder, B.generate_rich(32, 32))
        for name, source in features():
            extra = folder / "feature.blood"
            extra.write_text(source)
            inputs = files, [*files, extra]
            ms, info = servers[1].compile(folder / "with", inputs[1])
            if ms is None and info.startswith(BROKEN):
                bad.append(f"one {name}: {info}")
                print(f"FAIL {bad[-1]}", flush=True)
                servers[1].close()
                servers[1] = Server(candidate)
                continue
            if ms is None:
                refused.append(name)
                # A refusal has no stage times, but it must not take longer than a whole compile.
                times = [], []
                for _ in range(rounds):
                    for side in (0, 1):
                        start = time.perf_counter_ns()
                        _, info = servers[side].compile(folder / "with", inputs[side])
                        if str(info).startswith(BROKEN):
                            raise RuntimeError(f"{name}: {info}")
                        times[side].append((time.perf_counter_ns() - start) / 1e6)
                whole, refusal = map(med, times)
                if refusal > 1.5 * whole + 1:
                    bad.append(f"refusing one {name} takes {refusal:.2f} ms, a whole rich-1024 compile {whole:.2f} ms")
                    print(f"FAIL {bad[-1]}", flush=True)
                continue
            device, stages, target, i = ([], []), {}, rounds, LAUNCH + 3
            while len(device[1]) < target:
                # As in measure(): one launch is a few percent faster than the next, and so may be the one that starts first.
                if i == LAUNCH + 3:
                    i = 0
                    for server in servers:
                        server.close()
                    order.reverse()
                    for side in order:
                        servers[side] = Server(candidate)
                for side in ([1, 0] if i % 2 else [0, 1]):
                    ms, info = servers[side].compile(folder / f"side{side}", inputs[side])
                    if ms is None:
                        raise RuntimeError(f"{name}: {info}")
                    if i >= 3:
                        device[side].append(sum(info.values()))
                        for stage, value in info.items():
                            stages.setdefault(stage, ([], []))[side].append(value)
                i += 1
                if len(device[1]) == target:
                    cost, delta = slowdown(device[1], device[0], LAUNCH), med(device[1]) - med(device[0])
                    if target < MOST_ROUNDS and unsettled(cost, LIMITS["feature_slack"], delta, LIMITS["feature_ms"]):
                        target = min(MOST_ROUNDS, target * 2)
            # A stage that only this construct needs has no times on the plain side.
            grown = {s: (med(used) if used else 0) - (med(plain) if plain else 0) for s, (plain, used) in stages.items()}
            stage = max(grown, key=grown.get)
            slow = cost["ratio"] > LIMITS["feature_slack"] and delta > LIMITS["feature_ms"]
            plain, used = map(med, device)
            rows.append(dict(name=name, device=cost, rounds=target, plain_ms=round(plain, 4), used_ms=round(used, 4), stage=stage))
            if slow:
                bad.append(f"one {name} slows rich-1024 {plain:.2f} -> {used:.2f} ms device, {interval(cost)}, mostly in {stage}")
            print(f"{'FAIL' if slow else 'ok  '} one {name}: device {plain:.3f} -> {used:.3f} ms ({interval(cost)}, {target} rounds)", flush=True)
    for server in servers:
        with contextlib.suppress(Exception):
            server.close()
    if refused:
        print(f"     not compiled yet: {', '.join(refused)}", flush=True)
    return rows, refused, bad


def perf(candidate, base, rounds, loads, options=()):
    """Rows and problems. A program that is slow in wall time only is measured once more, after the
    others: a burst of other work on the host can last through all launches of one program."""
    loads = list(loads)
    rows, bad = measure(candidate, base, rounds, loads, options)
    again = [r["name"] for r in rows if r["regressed"] and all(w.startswith("wall ") for w in r["regressed"])]
    if again:
        print("once more, for wall time only: " + ", ".join(again), flush=True)
        second, worse = measure(candidate, base, rounds, [x for x in loads if x[0] in again], options)
        bad = [b for b in bad if b.split(":")[0] not in again] + worse
        rows = [r for r in rows if r["name"] not in again] + [
            dict(r, first_wall=next(q["wall"] for q in rows if q["name"] == r["name"])) for r in second]
    return rows, bad


def measure(candidate, base, rounds, loads, options=()):
    rows, bad = [], []
    exes = dict(new=candidate, old=base)
    servers = {k: Server(exe, *options) for k, exe in exes.items()}
    for name, sources in loads:
        with tempfile.TemporaryDirectory(dir=BUILD) as work:
            folder = Path(work)
            files = V.package(folder, sources)
            wall = {k: [] for k in servers}
            device = {k: [] for k in servers}
            stages = {k: {} for k in servers}
            failure = None
            med = statistics.median

            def growth(metric, samples):
                if metric == "wall":
                    samples, launch = {k: best(v) for k, v in samples.items()}, 1
                else:
                    launch = LAUNCH
                cost, delta = slowdown(samples["new"], samples["old"], launch), med(samples["new"]) - med(samples["old"])
                return cost, LIMITS[metric + "_slack"], delta, LIMITS["noise_ms"]

            # The same binary can be a few percent apart from one launch to the next.
            i, target = 0, rounds
            while len(wall["new"]) < target:
                if i == LAUNCH + 3:
                    i = 0
                    for server in servers.values():
                        server.close()
                    # Which one starts first is worth 1 to 4%, so they take turns.
                    servers = {k: Server(exes[k], *options) for k in reversed(servers)}
                for k in (["new", "old"] if i % 2 else ["old", "new"]):
                    ms, info = servers[k].compile(folder / k, files)
                    if ms is None:
                        failure = f"{k} compiler: {info}"
                        break
                    if i < 3:
                        continue
                    wall[k].append(ms)
                    device[k].append(sum(info.values()))
                    for stage, value in info.items():
                        stages[k].setdefault(stage, []).append(value)
                if failure:
                    break
                i += 1
                if len(wall["new"]) == target < MOST_ROUNDS and (
                        unsettled(*growth("device", device)) or unsettled(*growth("wall", wall))):
                    target = min(MOST_ROUNDS, target * 2)
            if failure:
                bad.append(f"{name}: {failure}")
                print(f"FAIL {name}: {failure}", flush=True)
                if BROKEN in failure:
                    break
                continue
        row = dict(name=name, rounds=target, device=slowdown(device["new"], device["old"], LAUNCH),
                   wall=slowdown(best(wall["new"]), best(wall["old"])))
        for k in servers:
            row[k] = dict(device_ms=round(med(device[k]), 4), device_min_ms=round(min(device[k]), 4),
                          wall_ms=round(med(best(wall[k])), 4), wall_min_ms=round(min(wall[k]), 4),
                          stages={s: round(med(v), 4) for s, v in stages[k].items()})
        why = []
        for metric in ("device", "wall"):
            delta = row["new"][metric + "_ms"] - row["old"][metric + "_ms"]
            if row[metric]["ratio"] > LIMITS[metric + "_slack"] and delta > LIMITS["noise_ms"]:
                why.append(f"{metric} {interval(row[metric])} of baseline")
        ceiling = LIMITS["device_ms"].get(name)
        if ceiling and row["new"]["device_min_ms"] > ceiling:
            why.append(f"best device time {row['new']['device_min_ms']:.3f} ms is over the {ceiling} ms ceiling")
        # The stages that grew most say where to look.
        old = row["old"]["stages"]
        grew = sorted(((v - old.get(s, 0), s) for s, v in row["new"]["stages"].items()), reverse=True)[:3]
        row["grew"] = {s: round(d, 4) for d, s in grew if d > 0.003}
        row["regressed"] = why
        rows.append(row)
        print(f"{'FAIL' if why else 'ok  '} {name:11s} device {row['old']['device_ms']:.3f} -> {row['new']['device_ms']:.3f} ms "
              f"({interval(row['device'])})  "
              f"wall {row['old']['wall_ms']:.3f} -> {row['new']['wall_ms']:.3f} ms ({interval(row['wall'])})  {target} rounds"
              + (f"  grew {row['grew']}" if why else ""), flush=True)
        bad += [f"{name}: {w}" for w in why]
    for s in servers.values():
        with contextlib.suppress(Exception):
            s.close()
    return rows, bad


def library_start(candidate, base, launches=9):
    """Milliseconds from launch to the first answer, nearly all of it CUDA setup and the library."""
    times = {"new": [], "old": []}
    with tempfile.TemporaryDirectory(dir=BUILD) as work:
        files = V.package(Path(work), {"main.blood": b"pub fn main() -> u8 { 3 }\n"})
        for i in range(launches):
            for k in (["new", "old"] if i % 2 else ["old", "new"]):
                start = time.perf_counter_ns()
                server = Server(dict(new=candidate, old=base)[k], *LIBRARY)
                ms, info = server.compile(Path(work) / k, files)
                times[k].append((time.perf_counter_ns() - start) / 1e6)
                server.close()
                if ms is None:
                    return None, [f"library start: {k} compiler: {info}"]
    cost = slowdown(times["new"], times["old"])
    old, new = statistics.median(times["old"]), statistics.median(times["new"])
    # Launch times vary, so only a slowdown the whole interval agrees on counts.
    slow = cost["low"] > LIMITS["wall_slack"]
    print(f"{'FAIL' if slow else 'ok  '} library start {old:.0f} -> {new:.0f} ms ({interval(cost)})", flush=True)
    return dict(old_ms=round(old, 1), new_ms=round(new, 1), wall=cost), [f"library start {interval(cost)} of baseline"] * slow


def cpu_ratio(candidate, rounds):
    """Fresh and warm builds of tree-8192, both compilers alternating within each round."""
    times = {k: [] for k in ("cpu_fresh", "gpu_fresh", "cpu_warm", "gpu_warm")}
    with tempfile.TemporaryDirectory(dir=BUILD) as work, V.server_process(candidate) as server:
        folder = Path(work)
        files = V.package(folder, B.generate_tree(13, 32)[0])
        assert V.resident(server, files) == 0
        steps = {
            "cpu_fresh": lambda i: V.run(V.oracle(db=f"db{i}"), folder),
            "gpu_fresh": lambda i: V.run([str(candidate), "gpu", *map(str, files)], folder),
            "cpu_warm": lambda i: V.run(V.oracle(db=f"db{i}"), folder),
            "gpu_warm": lambda i: B._assert_zero(V.resident_quick(server, files)),
        }
        for i in range(rounds):
            # A warm CPU build needs this round's store, so only the order of the pairs alternates.
            order = ["cpu_fresh", "gpu_fresh", "cpu_warm", "gpu_warm"] if i % 2 else ["gpu_fresh", "cpu_fresh", "gpu_warm", "cpu_warm"]
            for k in order:
                times[k] += V.measured(lambda _: steps[k](i), 1)
            shutil.rmtree(folder / f"db{i}", ignore_errors=True)
        V.compare(folder)
    med = {k: round(statistics.median(v), 3) for k, v in times.items()}
    return dict(median_ms=med, fresh=round(med["cpu_fresh"] / med["gpu_fresh"], 2),
                warm=round(med["cpu_warm"] / med["gpu_warm"], 2), raw=times)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--gpu", type=Path, help="candidate binary (default: make, then build/blood-gpu)")
    ap.add_argument("--base", default=LIMITS["revision"], help="baseline git revision")
    ap.add_argument("--rounds", type=int, default=40)
    ap.add_argument("--cpu-rounds", type=int, default=7)
    ap.add_argument("--cpu", action="store_true", help="compare with CPU Blood even on a busy host")
    ap.add_argument("--quick", action="store_true", help="two perf workloads, no CPU comparison")
    ap.add_argument("--perf-only", action="store_true", help="skip the differential tests")
    ap.add_argument("--json", type=Path, default=BUILD / "gate.json")
    args = ap.parse_args()
    BUILD.mkdir(exist_ok=True)
    bad, report = [], {}
    args.rounds = max(LAUNCH, args.rounds // LAUNCH * LAUNCH)

    if args.gpu is None:
        sp.run(["make", "-j2", f"NVCC={NVCC}"], cwd=ROOT, check=True, stdout=sp.DEVNULL)
        if "resources:" in (ROOT / "Makefile").read_text():
            if sp.run(["make", "resources", f"NVCC={NVCC}"], cwd=ROOT).returncode:
                bad.append("kernel resources (make resources)")
    candidate = (args.gpu or BUILD / "blood-gpu").resolve()
    base = baseline_binary(args.base)
    # The library loads only since library_revision, so those rows cannot use bf0b9e5.
    library_base = None if args.quick else baseline_binary(LIMITS["library_revision"])

    if not args.perf_only:
        bad += correctness(candidate)
    report["correctness"] = "skipped" if args.perf_only else "failed" if bad else "passed"
    slow = []
    with alone(), Watch() as watch:
        load = os.getloadavg()[0]
        rows, slow = perf(candidate, base, args.rounds, workloads(args.quick))
        if not args.quick:
            later_rows, later_slow = perf(candidate, library_base, args.rounds, later())
            rows += later_rows
            slow += later_slow
            copying_rows, copying_slow = perf(candidate, baseline_binary(LIMITS["copy_revision"]), args.rounds, copying())
            rows += copying_rows
            slow += copying_slow
            library_rows, library_slow = perf(candidate, library_base, args.rounds, with_library(), LIBRARY)
            report["library_start"], start_slow = library_start(candidate, library_base)
            rows += library_rows
            slow += library_slow + start_slow
        report["features"], report["features_refused"], costly = feature_cost(candidate, 30)
        slow += costly
        if not args.quick and not args.cpu and load >= 8:
            print(f"     CPU comparison skipped at load {load:.0f}: its ratios would be inflated (--cpu forces it)", flush=True)
        elif not args.quick and not slow:
            ratio = report["cpu"] = cpu_ratio(candidate, args.cpu_rounds)
            print(f"     CPU/GPU at 8192 functions: fresh {ratio['fresh']}x, warm {ratio['warm']}x  {ratio['median_ms']}", flush=True)
            for k, floor in LIMITS["cpu_ratio"].items():
                if ratio[k] < floor:
                    slow.append(f"{k} CPU/GPU ratio {ratio[k]} is under {floor}")

    load = max(load, os.getloadavg()[0])
    report.update(git=sp.run(["git", "describe", "--always", "--dirty"], cwd=ROOT, capture_output=True, text=True).stdout.strip(),
                  baseline=args.base, loadavg=round(load, 1), quiet=load < 4 and not watch.peak,
                  other_gpu_work=watch.peak, perf=rows, wrong=bad, slow=slow)
    args.json.write_text(json.dumps(report, indent=1) + "\n")
    if not report["quiet"]:
        print(f"note: not a quiet host (load {load:.1f}, other GPU work {watch.peak or 'none'}); do not publish CPU ratios from this run")
    verdict = "FAIL" if bad else "UNCLEAR" if watch.peak else "FAIL" if slow else "PASS"
    # A build that is wrong stays FAIL, but its timings are as doubtful beside another program.
    beside = f": {', '.join(sorted(watch.peak))} on the GPU as well" if watch.peak else ""
    print("\n  ".join([f"GATE {verdict}{beside}", *bad, *slow]), flush=True)
    if verdict == "UNCLEAR":
        print("another program computed on the card during the timing, so run this again without it")
    return dict(PASS=0, FAIL=1, UNCLEAR=2)[verdict]


if __name__ == "__main__":
    sys.exit(main())
