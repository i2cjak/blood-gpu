"""Mutate the test programs and compare the GPU compiler with the Blood oracle.

A crash, a hang, or an accepted program that Blood rejects is a failure.
Programs that only Blood accepts are counted: they show missing coverage.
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
    seeds = [f.read_text() for f in sorted(Path("tests").rglob("*.blood"))
             if "multi" not in str(f.parent) and "reject" not in str(f) and f.stat().st_size < 6000]
    # Blood allows @intrinsic only in its own library, so mutants of such a file say nothing
    # new. tests/gaps/reject records that blood-gpu accepts it.
    seeds = [s for s in seeds if "@intrinsic" not in s]
    pool = [t for s in seeds for t in TOKEN.findall(s)]
    keep = ROOT / "build/fuzz"
    keep.mkdir(parents=True, exist_ok=True)
    log = open(keep / f"{a.seed}.log", "w+b")
    start = lambda: sp.Popen([a.gpu, "--server"], stdin=sp.PIPE, stdout=sp.PIPE,
                             stderr=log)
    server, results, bad = start(), [], 0
    for n in range(a.count):
        file = keep / f"{a.seed}_{n}.blood"
        file.write_text(mutate(rng, rng.choice(seeds), pool))
        r = request(server, keep / "out", file)
        if r in ("hang", "crash") or r == 2:
            log.seek(0)
            print(r, file, log.read().decode(errors="replace").splitlines()[-1:], flush=True)
            log.seek(0, 2)
            bad += 1
            server.kill()
            server.wait()
            if bad == 10:
                break
            server = start()
        results.append((file, r))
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
            return file, r, p.returncode, p.stderr.decode(errors="replace").split("\n")[0]

    tally = {}
    with ThreadPoolExecutor(8) as pool_:
        for file, r, cpu, why in pool_.map(judge, sample):
            key = ("gpu-ok" if r == 0 else "gpu-reject") + (" cpu-ok" if cpu == 0 else " cpu-reject")
            tally[key] = tally.get(key, 0) + 1
            if cpu not in (0, 1):
                bad += 1
                print("oracle failure", file.name, cpu, why[:170], flush=True)
            elif r == 0 and cpu:
                bad += 1
                print("too permissive", file.name, why[:170], flush=True)
            elif r == 0 or cpu:
                file.unlink()
            elif a.strict:
                bad += 1
    print(len(results), "mutants,", ok, "accepted; compared:", tally)
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main())
