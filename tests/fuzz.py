"""Mutate the test programs and compare the GPU compiler with the Blood oracle.

A crash, a hang, or an accepted program that Blood rejects is a failure. A program that
both accept is run from both builds, and a different exit code or output is a failure.
Programs that only Blood accepts are counted and named: they show missing coverage. When the
unchanged test is refused with the same message, the mutant is counted as a known gap.
Mutants of tests/with_std are compiled with --std. Programs run in a bubblewrap sandbox
without network that can write only to their own folder.
Use --features to run targeted paired mutations in dev and release instead.
usage: tests/fuzz.py [--gpu BIN] [--count N] [--oracle N] [--seed N]
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import random
import re
import select
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
os.chdir(ROOT)
sys.path.insert(0, str(ROOT))
import verify as v

TOKEN = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|\w+|\s+|.', re.S)


def mutate(rng, text, pool):
    parts = TOKEN.findall(text)
    for _ in range(rng.choice([1, 1, 1, 2, 4])):
        i = rng.randrange(len(parts))
        op = rng.randrange(6)
        if op == 0:
            del parts[i]
        elif op == 1:
            parts.insert(i, parts[i])
        elif op == 2:
            j = rng.randrange(len(parts))
            parts[i], parts[j] = parts[j], parts[i]
        elif op == 3:
            parts[i] = rng.choice(pool)
        elif op == 4:
            parts = parts[:i + 1]
        else:
            s = parts[i]
            j = rng.randrange(len(s) + 1)
            parts[i] = s[:j] + rng.choice('"\\{}()[]$;.\n/0a') + s[j:]
        if not parts:
            break
    return "".join(parts)


def request(server, out, file, timeout=20):
    try:
        server.stdin.write(f"{out}\t{file}\n".encode())
        server.stdin.flush()
    except BrokenPipeError:
        return "crash"
    if not select.select([server.stdout], [], [], timeout)[0]:
        return "hang"
    line = server.stdout.readline()
    return int(line) if line in (b"0\n", b"1\n", b"2\n") else "crash"


def refusal(log, start):
    """The message the compiler wrote to its log from there on, without the position."""
    with open(log.name, "rb") as f: # a reader of its own: the compiler writes where `log` stands
        f.seek(start)
        return re.sub(r" at byte \d+$", "", f.read().decode(errors="replace").strip())


def execute(exe, folder):
    """Exit code, output and trap category (or stderr); "timeout" if it runs on."""
    out, err = folder / "stdout", folder / "stderr"
    with out.open("wb") as o, err.open("wb") as e:
        p = sp.Popen(["prlimit", "--as=8589934592", "--fsize=8388608", "--core=0", "bwrap",
                      "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc",
                      "--tmpfs", "/tmp", "--bind", folder, folder, "--chdir", folder,
                      "--unshare-all", "--die-with-parent", exe],
                     stdin=sp.DEVNULL, stdout=o, stderr=e)
        try:
            code = p.wait(5)
        except sp.TimeoutExpired:
            p.kill()
            p.wait()
            return "timeout"
    text = err.read_bytes()
    return code, out.read_bytes(), v.trap_category(text) if code == 101 else text


def same_run(folder, gpu):
    """Compare the two builds. A program whose own CPU runs differ says nothing."""
    (folder / "run").mkdir()
    runs = []
    for exe in (folder / "cpu_dev", gpu):
        work = folder / "run" / str(len(runs))
        work.mkdir()
        # Same name and folder for both, in case the program prints them.
        os.replace(exe, folder / "program")
        os.rename(work, folder / "work")
        runs.append(execute(folder / "program", folder / "work"))
        os.rename(folder / "work", work)
        os.replace(folder / "program", exe)
    if runs[0] == runs[1]:
        return "same", ""
    (folder / "work").mkdir()
    os.replace(folder / "cpu_dev", folder / "program")
    if execute(folder / "program", folder / "work") != runs[0]:
        return "varies", ""
    return "different", f"Blood {str(runs[0])[:120]} ours {str(runs[1])[:120]}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", default="build/blood-gpu")
    ap.add_argument("--count", type=int, default=2000)
    ap.add_argument("--oracle", type=int, default=300)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--features", action="store_true",
                    help="paired semantic mutations, both modes, exact runtime comparison")
    ap.add_argument("--strict", action="store_true",
                    help="also fail on missing GPU coverage")
    a = ap.parse_args()
    if a.features:
        from feature_fuzz import compare_features
        return compare_features(a, request)
    rng = random.Random(a.seed)
    # tests/gaps/run records wrong results. A mutant that shows one again is counted, not failed.
    seeds = [(f.read_text(), "with_std" in f.parts, "gaps" in f.parts and "run" in f.parts, f)
             for f in sorted(Path("tests").rglob("*.blood"))
             if "multi" not in str(f.parent) and "reject" not in str(f) and f.stat().st_size < 6000]
    # Blood allows @intrinsic only in its own library, so mutants of such a file say nothing
    # new. tests/gaps/reject records that blood-gpu accepts it.
    # The same goes for names Blood keeps to std; those files state their exit code as "// want N".
    seeds = [s for s in seeds if "@intrinsic" not in s[0] and not s[0].startswith("// want ")]
    pool = [t for s, *_ in seeds for t in TOKEN.findall(s)]
    keep = ROOT / "build/fuzz"
    keep.mkdir(parents=True, exist_ok=True)
    log = open(keep / f"{a.seed}.log", "w+b")
    start = lambda std: sp.Popen([a.gpu, *(["--std", v.library()] if std else []), "--server"],
                                 stdin=sp.PIPE, stdout=sp.PIPE, stderr=log)
    results, bad = [], 0
    mutants, known, origin, message = [], set(), {}, {}
    for n in range(a.count):
        text, std, recorded, seed = rng.choice(seeds)
        file = keep / f"{a.seed}_{n}.blood"
        if recorded:
            known.add(file)
        file.write_text(mutate(rng, text, pool))
        origin[file] = std, seed
        mutants.append((std, n, file))
    # One server at a time: a place in the GPU queue is meant for one.
    for std in (False, True):
        if bad == 10:
            break
        server = start(std)
        for _, _, file in (m for m in mutants if m[0] == std):
            written = os.path.getsize(log.name)
            r = request(server, file.with_suffix(".out"), file)
            if r == 1:
                message[file] = refusal(log, written)
            if r in ("hang", "crash") or r == 2:
                log.seek(0)
                print(r, file, log.read().decode(errors="replace").splitlines()[-1:], flush=True)
                log.seek(0, 2)
                bad += 1
                server.kill()
                server.wait()
                if bad == 10:
                    break
                server = start(std)
            results.append((file, r))
        if server.poll() is None:
            server.stdin.close()
            server.wait()

    # Accepted mutants first: those are where a missing check would show.
    order = sorted((x for x in results if x[1] in (0, 1)), key=lambda x: x[1])
    ok = sum(x[1] == 0 for x in order)
    accepted = min(ok, max((2 * a.oracle + 2) // 3, a.oracle - (len(order) - ok)))
    sample = order[:accepted] + order[ok:ok + a.oracle - accepted]

    def judge(item):
        file, r = item
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as work:
            folder = Path(work)
            v.package(folder, {"main.blood": file.read_bytes()})
            p = v.run(v.oracle("main"), folder, False)
            ran = same_run(folder, file.with_suffix(".out")) if r == p.returncode == 0 else ("", "")
            return file, r, p.returncode, p.stderr.decode(errors="replace").split("\n")[0], *ran

    def seed_refusals(files):
        """What the compiler says to the unchanged tests behind these mutants, or None."""
        nonlocal bad
        said = {}
        for std in (False, True):
            wanted = sorted({origin[f][1] for f in files if origin[f][0] == std})
            if not wanted:
                continue
            server = start(std)
            for seed in wanted:
                written, out = os.path.getsize(log.name), keep / f"{a.seed}_seed.out"
                r = request(server, out, seed.resolve())
                out.unlink(missing_ok=True)
                said[seed] = refusal(log, written) if r == 1 else None
                if r not in (0, 1):
                    print(r, seed, flush=True)
                    bad += 1
                    server.kill()
                    server.wait()
                    server = start(std)
            server.stdin.close()
            server.wait()
        return said

    tally, refused = {}, []
    with ThreadPoolExecutor(8) as pool_:
        for file, r, cpu, why, ran, detail in pool_.map(judge, sample):
            key = ("gpu-ok" if r == 0 else "gpu-reject") + (" cpu-ok" if cpu == 0 else " cpu-reject")
            tally[key] = tally.get(key, 0) + 1
            if ran:
                tally["ran " + ran] = tally.get("ran " + ran, 0) + 1
            if cpu not in (0, 1):
                bad += 1
                print("oracle failure", file.name, cpu, why[:170], flush=True)
            elif r == 0 and cpu:
                bad += 1
                print("too permissive", file.name, why[:170], flush=True)
            elif ran == "different" and file in known:
                tally["known gap"] = tally.get("known gap", 0) + 1
                print("known gap, other result", file.name, detail, flush=True)
            elif ran == "different":
                bad += 1
                print("wrong result", file.name, detail, flush=True)
            elif r == 0 or cpu:
                file.unlink()
            else:
                refused.append(file)
                bad += a.strict
    said = seed_refusals(refused)
    for file in refused:
        seed = origin[file][1]
        if said[seed] is not None and said[seed] == message[file]:
            tally["known gap, refused"] = tally.get("known gap, refused", 0) + 1
            print("known gap, refused like its seed", file.name, seed, flush=True)
        else:
            print("refused, Blood accepts", file.name, message[file], flush=True)
    for file, _ in results:
        file.with_suffix(".out").unlink(missing_ok=True)
    print(len(results), "mutants,", ok, "accepted; compared:", tally)
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main())
