"""bench/gpu.sh check python3 tests/simd_overflow.py [--gpu build/blood-gpu] [--oracle]

Integer vector + - * << >> and negation in every shape of std.simd, with one lane at or past
its limit: first, last, and both sides of the middle. Outside @overflow(wrap) such a lane or
shift count traps, inside it the lane wraps and the count is taken modulo the lane width. One program per shape takes the case as its argument, and has to do what
Blood's --dev and --release builds do. tests/simd_overflow holds single programs, most of
which trap: every lane at its limit, closures, called functions, a number on the right. --oracle only checks Blood against the arithmetic here.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

SHAPES = [("i8", 16), ("i8", 32), ("i8", 64), ("u8", 16), ("u8", 32), ("u8", 64), ("i16", 8), ("i16", 16), ("u16", 16),
          ("i32", 4), ("i32", 8), ("i32", 16), ("u32", 4), ("u32", 8), ("u32", 16), ("u64", 2), ("u64", 4), ("u64", 8)]
NAME = "simd_overflow"
FILES = sorted((ROOT / "tests/simd_overflow").glob("*.blood"))
OPS = {"add": "+", "sub": "-", "mul": "*", "neg": "-", "shl": "<<", "shr": ">>"}
# What the other lanes hold: left, right, result.
REST = {"add": (1, 2, 3), "sub": (3, 2, 1), "mul": (2, 3, 6), "neg": (1, 0, -1), "shl": (3, 1, 6), "shr": (6, 1, 3)}


def pairs(op, sign, bits):
    lo, hi = (-(1 << bits - 1), (1 << bits - 1) - 1) if sign else (0, (1 << bits) - 1)
    half, root = 1 << bits - 1, 1 << bits // 2
    if op == "neg":
        return [(hi, 0), (lo + 1, 0), (lo, 0)]
    if op in ("shl", "shr"):
        return [(v, n) for v in (hi, lo, 3) for n in (0, 1, bits - 1, bits, bits + 1, 2 * bits, -1 if sign else hi)] + ([(3, 256)] if bits > 8 else [])
    if op == "add":
        return [(hi - 1, 1), (hi, 0), (hi, 1), (hi, hi)] + ([(lo + 1, -1), (lo, hi), (lo, -1), (lo, lo)] if sign else [(half, half), (half, half - 1)])
    if op == "sub":
        return [(lo + 1, 1), (hi, hi), (lo, 1)] + ([(-1, hi), (-1, lo), (0, lo), (hi, -1), (-2, hi)] if sign else [(hi - 1, hi), (half, hi), (half, half)])
    return [(hi, 1), (hi, 2), (hi, hi), (root, root // 2 - 1), (root, root)] + ([(lo, 1), (hi, -1), (lo, -1), (root, -root // 2), (lo, lo)] if sign else [(half, 2), (root - 1, root + 1)])


def cases(elem, lanes):
    sign, bits = elem[0] == "i", int(elem[1:])
    out = []
    for op in OPS:
        if op == "neg" and not sign:
            continue
        for a, b in pairs(op, sign, bits):
            exact = {"add": a + b, "sub": a - b, "mul": a * b, "neg": -a, "shl": a << b % bits, "shr": a >> b % bits}[op]
            trap = ("shift_out_of_bounds" if not 0 <= b < bits else "") if op in ("shl", "shr") else None
            wrapped = exact & (1 << bits) - 1
            if sign and wrapped >> bits - 1:
                wrapped -= 1 << bits
            if trap is None:
                trap = "integer_overflow" if exact != wrapped else ""
            for lane in sorted({0, lanes // 2 - 1, lanes // 2, lanes - 1}):
                for how in ("", "_set", "_wrap"):
                    if op == "neg" and how == "_set":
                        continue
                    out.append((op + how, a, b, lane, wrapped, "" if how == "_wrap" else trap))
    return out


def source(elem, lanes):
    vec, arr = f"std.simd.{elem}x{lanes}", f"[{elem}; {lanes}]"
    text = [f"fn one(v: {elem}, lane: u64, rest: {elem}) -> {arr} {{\n    let a: {arr} = [rest; {lanes}]\n    a[lane] = v\n    a\n}}",
            f"fn right(r: {arr}, lane: u64, want: {elem}, rest: {elem}) -> u8 {{\n    for i in 0..{lanes} {{\n"
            f"        if i == lane {{ if r[i] != want {{ return 7 }} }} else {{ if r[i] != rest {{ return 8 }} }}\n    }}\n    42\n}}"]
    for op, sym in OPS.items():
        if op == "neg":
            if elem[0] == "i":
                for how, mark in (("", ""), ("_wrap", "@overflow(wrap)\n")):
                    text.append(f"{mark}fn neg{how}(a: {arr}, b: {arr}) -> {arr} {{ {vec}.to_array(-{vec}.from_array(a)) }}")
            continue
        for how, mark in (("", ""), ("_wrap", "@overflow(wrap)\n")):
            text.append(f"{mark}fn {op}{how}(a: {arr}, b: {arr}) -> {arr} {{ {vec}.to_array({vec}.from_array(a) {sym} {vec}.from_array(b)) }}")
        text.append(f"fn {op}_set(a: {arr}, b: {arr}) -> {arr} {{\n    let x = {vec}.from_array(a)\n    x {sym}= {vec}.from_array(b)\n    {vec}.to_array(x)\n}}")
    # The case is chosen at run time, so no compiler can work the result out.
    main = ["fn main() -> u8 needs { std.sys.Env } {", "    let digits = std.sys.Env.arg_bytes(0) ?? return 1", "    let n: u64 = 0",
            "    for c in digits.view_of() { n = n * 10 + (c - 48).to_u64() }"]
    for i, (name, a, b, lane, want, _) in enumerate(cases(elem, lanes)):
        x, y, z = REST[name.split("_")[0]]
        main.append(f"    if n == {i} {{ return right({name}(one({a}, {lane}, {x}), one({b}, {lane}, {y})), {lane}, {want}, {z}) }}")
    return "\n".join(text + main + ["    2", "}"]) + "\n"


def runs(exe, count):
    out = []
    for i in range(count):
        p = subprocess.run([exe, str(i)], cwd=exe.parent, stdin=subprocess.DEVNULL, capture_output=True, timeout=10)
        out.append((p.returncode, p.stdout, V.trap_category(p.stderr) if p.returncode == 101 else p.stderr))
    return out


def wanted(folder, shape):
    V.package(folder, {"main.blood": source(*shape).encode()})
    expected = [(101, b"", trap) if trap else (42, b"", b"") for *_, trap in cases(*shape)]
    for mode in ("dev", "release"):
        built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
        if built.returncode:
            return expected, [f"Blood --{mode} refuses {shape}: {built.stderr.decode(errors='replace')[:400]}"]
        seen = runs(folder / f"cpu_{mode}", len(expected))
        wrong = [f"Blood --{mode} {shape} {c}: {s}" for c, s, w in zip(cases(*shape), seen, expected) if s != w]
        if wrong:
            return expected, wrong
    return expected, []


def single(folder, f):
    """What both of Blood's builds do with one program."""
    V.package(folder, {"main.blood": f.read_bytes()})
    seen = []
    for mode in ("dev", "release"):
        built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
        if built.returncode:
            return [], [f"Blood --{mode} refuses {f.name}: {built.stderr.decode(errors='replace')[:400]}"]
        seen.append(runs(folder / f"cpu_{mode}", 1))
    return seen[0], [] if seen[0] == seen[1] else [f"Blood's builds differ: {seen}"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    parser.add_argument("--oracle", action="store_true")
    options = parser.parse_args()
    gpu, bad, total = V.resolve_cli_path(options.gpu), 0, 0
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp, ThreadPoolExecutor(6) as pool:
        work = [(f"{e}x{n}", source(e, n), cases(e, n), (e, n)) for e, n in SHAPES] + [(f.stem, f.read_text(), [f.name], f) for f in FILES]
        folders = [Path(tmp, name) for name, *_ in work]
        for folder, (_, text, _, _) in zip(folders, work):
            folder.mkdir()
            (folder / "main.blood").write_text(text)
        wants = [pool.submit(single if isinstance(key, Path) else wanted, folder, key) for folder, (*_, key) in zip(folders, work)]
        codes = ["0"] * len(work)
        if not options.oracle:
            server = subprocess.run([gpu, "--std", V.library(), "--server"], cwd=ROOT, capture_output=True, text=True, timeout=120,
                                    input="".join(f"{f / 'gpu'}\t{f / 'main.blood'}\n" for f in folders))
            codes = re.findall(r"^\d+$", server.stdout, re.M)
            if len(codes) != len(work):
                sys.exit(f"the server answered {len(codes)} of {len(work)} requests: {server.stderr[:400]}")
        got = [pool.submit(runs, f / "gpu", len(w[2])) if c == "0" and not options.oracle else None for f, w, c in zip(folders, work, codes)]
        for (name, _, each, _), want, seen, code in zip(work, wants, got, codes):
            expected, wrong = want.result()
            if code != "0":
                wrong.append(f"{name} refused with {code}")
            if seen:
                wrong += [f"{name} {c}: {s}, Blood {w}" for c, s, w in zip(each, seen.result(), expected) if s != w]
            total += len(each)
            bad += len(wrong)
            print(f"{'FAIL' if wrong else 'ok'} {name} {len(each)} cases", *wrong[:6], sep="\n    " if wrong else " ")
    print(f"{NAME}: {total} cases, {bad} wrong")
    sys.exit(bad != 0)


if __name__ == "__main__":
    main()
