#!/usr/bin/env python3
"""Ownership verdicts of blood-gpu against upstream Blood 0.0.26.

cases.txt holds small programs under `=== name | verdict` lines, where verdict is
`accept` or the rule upstream names when it rejects.
  check.py --gpu BIN     compare BIN's verdicts (run it under bench/gpu.sh check)
  check.py --oracle      ask .local/blood again and rewrite the verdicts
  check.py --new         ask it only about cases whose verdict is still ?
"""
import argparse, os, re, subprocess as sp, sys, tempfile, threading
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


def long_functions():
    """6,000 lines that copy a nested tuple, or 20 wide ones in turn, too long to list. The pass counts its steps through types
    in each function, and the bound has to grow with the function."""
    ty = "(u64, (u64, (u64, (u64, u64))))"
    head = ("struct R { s: str }\nfn pass<T>(move x: T) -> T { x }\nfn eat(move r: R) -> u8 { 1 }\nfn main() -> u8 {\n"
            f" let r = R {{ s: \"a\" }}\n let a: {ty} = (1u64, (2u64, (3u64, (4u64, 5u64))))\n" + " a = pass(a)\n" * 6000)
    few = "(Option<u64>, Option<u64>, Option<u64>, Option<%s>)"
    names = [f"({few % a}, {few % b}, " + ", ".join([few % "u64"] * 6) + ")" for a in ("u8", "u16", "u32", "i64", "bool") for b in ("u8", "u16", "u32", "bool")]
    none = "(" + ", ".join(["(.None, .None, .None, .None)"] * 8) + ")"
    wide = ("fn pass<T>(move x: T) -> T { x }\nfn main() -> u8 {\n" + "".join(f" let a{i}: {t} = {none}\n" for i, t in enumerate(names))
            + "".join(f" a{i % 20} = pass(a{i % 20})\n" for i in range(6000)) + " 3\n}\n")
    return [["long_wide_copies", "accept", wide], ["long_copies", "accept", head + " eat(move r)\n}\n"],
            ["long_copies_twice", "use_after_move", head + " eat(move r) + eat(move r)\n}\n"]]


def linear_patterns():
    """Spread enum references across declaration groups and exercise a late linear payload."""
    for count, wrapper in [(65, "E{}"), (100, "S{}"), (500, "(E{}, u64)")]:
        source = ["linear struct Tok { id: u64 }"]
        for i in range(count):
            leaf = "Tok" if i == count - 1 else "u64"
            source.append(f"enum E{i} {{ Value({leaf}), Empty }}")
            source.append(f"struct S{i} {{ x: E{i} }}")
            source.extend(f"struct Pad{i}_{k} {{}}" for k in range(30))
        fields = [wrapper.format(i) for i in range(count)]
        arms = [f"A{i}(" + ", ".join(fields[i:i+10]) + ")" for i in range(0, count, 10)]
        source.append("enum Wide { Empty, " + ", ".join(arms) + " }")
        source.append("pub fn main() -> u8 { 42 }")
        head = "\n".join(source) + "\n"
        yield [f"linear_fan_{count}", "accept", head + "fn probe(move x: Wide) -> Wide { move x }\n"]
        if count == 500:
            yield ["linear_fan_discard", "linear_not_consumed", head + "fn probe(move x: Wide) { }\n"]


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


# These call the library, which Blood always has. Without it blood-gpu would refuse them for an unknown name.
WITH_STD = {"ot11", "lent_seg_local"}


def gpu(cases, binary, show):
    std = (ROOT / ".local").resolve().parent / "ref/blood/std"
    bad = []
    for flags, part in (([], [c for c in cases if c[0] not in WITH_STD]), (["--std", std], [c for c in cases if c[0] in WITH_STD])):
        if part:
            bad += ask_gpu(part, [binary, *flags, "--server"], show)
    print(f"{len(cases) - len(bad)}/{len(cases)} ownership verdicts agree")
    return bool(bad) or not cases


def ask_gpu(cases, command, show):
    bad = []
    with tempfile.TemporaryDirectory(dir=ROOT / ".local/tmp") as d:
        src = Path(d, "main.blood")
        server = sp.Popen(command, text=True, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.STDOUT)
        for name, verdict, text in cases:
            src.write_text(text)
            server.stdin.write(f"{d}/out\t{src}\n")
            server.stdin.flush()
            said = ""
            late = threading.Timer(60, server.kill)
            late.start()
            while not (line := server.stdout.readline()).strip().isdigit():
                if not line:
                    sys.exit(f"{name}: the compiler died or took a minute: {said}")
                said += line.strip()
            late.cancel()
            ok = line.strip() == "0"
            # A refusal for want of a name or of room says nothing about ownership.
            other = not ok and "unbound" not in verdict and re.match("unknown name|arena or nesting", said)
            if ok != (verdict == "accept") or other:
                bad.append(name)
                print(f"FAIL {name}: upstream {verdict}, gpu {'accept' if ok else said}")
            elif show:
                print(f"ok   {name}: {verdict} / {said or 'accept'}")
        server.stdin.close()
        server.wait()
    return bad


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
        sys.exit(gpu([c for c in cases + long_functions() + list(linear_patterns()) if o.filter in c[0]], o.gpu, o.v))


if __name__ == "__main__":
    main()
