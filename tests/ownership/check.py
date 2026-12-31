#!/usr/bin/env python3
"""Ownership verdicts of blood-gpu against upstream Blood 0.0.26.

cases.txt holds small programs under `=== name | verdict` lines, where verdict is
`accept` or the rule upstream names when it rejects.
  check.py --gpu BIN     compare BIN's verdicts (run it under bench/gpu.sh check)
  check.py --oracle      ask .local/blood again and rewrite the verdicts
  check.py --new         ask it only about cases whose verdict is still ?
"""
import argparse, os, re, subprocess as sp, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
CASES = HERE / "cases.txt"


def load():
    out = []
    for part in re.split(r"^=== ", CASES.read_text(), flags=re.M)[1:]:
        head, src = part.split("\n", 1)
        name, _, verdict = head.partition("|")
        out.append([name.strip(), verdict.strip(), src])
    return out


def ask(source):
    """Blood's exit code and output for one program."""
    env = dict(os.environ, BLOOD_CACHE_DIR=str(ROOT / ".local/cache/blood"), XDG_CACHE_HOME=str(ROOT / ".local/cache"))
    with tempfile.TemporaryDirectory(dir=ROOT / ".local/tmp") as d:
        sp.run(["git", "init", "-q", d], check=True)
        Path(d, "package.blood").write_text('Package { name: "demo" }\n')
        Path(d, "main.blood").write_text(source)
        p = sp.run([ROOT / ".local/blood", "--db", "store", "check", "main.blood"], cwd=d, env=env, capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr


def oracle(case):
    code, said = ask(case[2])
    if code == 0:
        return "accept"
    m = re.search(r"(?:rejected|unsupported) (\w+)", said)
    if not m:
        sys.exit(f"{case[0]}: the oracle failed: {said[:300]}")
    return m.group(1)


def gpu(cases, binary, show):
    bad = []
    with tempfile.TemporaryDirectory(dir=ROOT / ".local/tmp") as d:
        src = Path(d, "main.blood")
        server = sp.Popen([binary, "--server"], text=True, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.STDOUT)
        for name, verdict, text in cases:
            src.write_text(text)
            server.stdin.write(f"{d}/out\t{src}\n")
            server.stdin.flush()
            said = ""
            while not (line := server.stdout.readline()).strip().isdigit():
                if not line:
                    sys.exit(f"{name}: the compiler died: {said}")
                said += line.strip()
            ok = line.strip() == "0"
            if ok != (verdict == "accept"):
                bad.append(name)
                print(f"FAIL {name}: upstream {verdict}, gpu {'accept' if ok else said}")
            elif show:
                print(f"ok   {name}: {verdict} / {said or 'accept'}")
        server.stdin.close()
        server.wait()
    print(f"{len(cases) - len(bad)}/{len(cases)} ownership verdicts agree")
    return bool(bad)


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--gpu")
    a.add_argument("--oracle", action="store_true")
    a.add_argument("--new", action="store_true", help="like --oracle, but only for cases whose verdict is ?")
    a.add_argument("--filter", default="")
    a.add_argument("-v", action="store_true")
    o = a.parse_args()
    cases = load()
    if o.oracle or o.new:
        chosen = [c for c in cases if o.oracle or c[1] == "?"]
        with ThreadPoolExecutor(4) as pool:
            for case, verdict in zip(chosen, pool.map(oracle, chosen)):
                if case[1] and case[1] != verdict:
                    print(f"{case[0]}: {case[1]} -> {verdict}")
                case[1] = verdict
        CASES.write_text("".join(f"=== {n} | {v}\n{s}" for n, v, s in cases))
    if o.gpu:
        sys.exit(gpu([c for c in cases if o.filter in c[0]], o.gpu, o.v))


if __name__ == "__main__":
    main()
