"""Compare independent size and alignment columns for seeded source types."""
import argparse
from pathlib import Path
import random
import subprocess
import tempfile

from map_source import ROOT, V

SEED = 20261230
NUMBERS = ["u8", "u16", "u32", "u64", "f32", "f64"]
OTHER = ["bool", "str", "[u8]", "[u64]"]
IO = "needs { std.sys.Stdio } fails { std.sys.IoError }"


def program(rng, batch):
    lines = [f"fn measure<T>() {IO} {{",
             "    let s = std.mem.size_of<T>(); let a = std.mem.align_of<T>()",
             r'    std.sys.Stdio.write_out("$s $a\n")?', "}"]
    calls = []

    def fields(types):
        return ", ".join(f"v{i}: {ty}" for i, ty in enumerate(types))

    def draw(pool):
        ty = rng.choice(pool)
        if rng.randrange(3) == 0:
            ty = f"[{ty}; {rng.randint(1, 9)}]"
        return ty

    def members(pool):
        return [draw(pool) for _ in range(rng.randint(1, 5))]

    # Limit graph depth by choosing children only from previous layers.
    numeric = NUMBERS.copy()
    for layer in range(3):
        children = numeric.copy()
        for i in range(8):
            name = f"N{batch}_{layer}_{i}"
            lines.append(f"struct {name} {{ {fields(members(children))} }}")
            numeric.append(name)
            calls.append(f"measure<{name}>()?")
    # Only numeric payloads are supported. This avoids niche encodings.
    pool = numeric + OTHER
    for i in range(16):
        name = f"E{batch}_{i}"
        variants = [f"Case{j} {{ {fields(members(numeric))} }}" for j in range(rng.randint(2, 5))]
        lines.append(f"enum {name} {{ " + ", ".join(variants) + " }")
        pool.append(name)
        calls.append(f"measure<{name}>()?")
    for layer in range(2):
        children = pool.copy()
        for i in range(12):
            name = f"R{batch}_{layer}_{i}"
            lines.append(f"struct {name} {{ {fields(members(children))} }}")
            pool.append(name)
            calls.append(f"measure<{name}>()?")
    # Forward through a generic function, so the key's layout is unknown
    # when the record's layout computation is lowered.
    for i in range(4):
        name = f"G{batch}_{i}"
        parts = ["T", "u64", *members(NUMBERS + OTHER)]
        rng.shuffle(parts)
        lines.append(f"struct {name}<T> {{ {fields(parts)} }}")
        lines.append(f"fn open{i}<T>() {IO} {{ measure<{name}<T>>()? }}")
        for ty in ["u8", "str", "[u16]", draw(numeric), rng.choice(pool)]:
            calls.append(f"open{i}<{ty}>()?")
    main = []
    for start in range(0, len(calls), 12):
        lines.extend([f"fn part{start}() {IO} {{", *calls[start:start+12], "}"])
        main.append(f"part{start}()?")
    lines.extend([f"pub fn main() -> u8 {IO} {{", *main, "0", "}"])
    return "\n".join(lines) + "\n", calls


def doubling(depth):
    lines = ["struct D0 { byte: u8, word: u64 }"]
    for n in range(1, depth + 1):
        lines.append(f"struct D{n} {{ left: D{n-1}, right: D{n-1} }}")
    lines.extend([f"pub fn main() -> u8 {IO} {{",
                  f"    let s = std.mem.size_of<D{depth}>()",
                  f"    let a = std.mem.align_of<D{depth}>()",
                  r'    std.sys.Stdio.write_out("$s $a\n")?',
                  "    0", "}"])
    return "\n".join(lines) + "\n", [f"D{depth}"]


def observe(binary, count):
    proc = subprocess.run([binary], capture_output=True, timeout=10, check=True)
    rows = [tuple(map(int, line.split())) for line in proc.stdout.splitlines()]
    if proc.stderr or len(rows) != count or any(len(row) != 2 for row in rows):
        raise RuntimeError((binary, proc.stderr[:200], len(rows), count))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    parser.add_argument("--seed", type=int, default=SEED)
    args = parser.parse_args()
    rng = random.Random(args.seed)
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        requests, checks = [], []
        programs = [program(rng, batch) for batch in range(16)]
        programs.extend(doubling(depth) for depth in (12, 20))
        for batch, (source, calls) in enumerate(programs):
            folder = Path(tmp, str(batch))
            src, = V.package(folder, {"main.blood": source.encode()})
            for mode in ("dev", "release"):
                result = V.run(V.oracle(mode=mode), folder, False)
                if result.returncode:
                    raise RuntimeError((batch, mode, result.stderr[:500]))
                rows = observe(folder / f"cpu_{mode}", len(calls))
                if mode == "dev":
                    expected = rows
                else:
                    compare(args.seed, batch, calls, expected, rows, mode)
            out = folder / "gpu"
            requests.append(f"{out}\t{src}\n")
            checks.append((out, calls, expected))
        cmd = [ROOT/"bench/gpu.sh", "check", "timeout", "-s", "KILL", "180",
               args.gpu.resolve(), "--std", V.library(), "--server"]
        run = subprocess.run(cmd, input="".join(requests), capture_output=True, text=True, check=True)
        replies = run.stdout.splitlines()
        if replies != ["0"]*len(checks):
            raise RuntimeError((args.seed, replies, run.stderr[:500]))
        for batch, (out, calls, expected) in enumerate(checks):
            compare(args.seed, batch, calls, expected, observe(out, len(calls)), "GPU")
            if batch >= 16:
                print(calls[0], expected[0])
        print(f"seed {args.seed}, {sum(len(c) for _, c, _ in checks)} size/alignment pairs matched both Blood modes")


def compare(seed, batch, calls, expected, actual, mode):
    for call, want, got in zip(calls, expected, actual):
        if want != got:
            raise AssertionError((seed, batch, call, "dev", want, mode, got))


if __name__ == "__main__":
    main()
