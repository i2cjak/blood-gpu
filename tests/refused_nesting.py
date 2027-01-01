#!/usr/bin/env python3
"""Types nested too deep for one operation must be refused cleanly and leave the server usable.

Each of 20 server processes gets structs nested 2 to 60 levels deep, with a derived std.Show, std.Eq
or std.Ord. After every one it compiles an ordinary program, whose output is written out below.
A refusal has to be the compiler's own message about its limits, the same one in every process, and
must leave no output file.
"""
import argparse
import collections
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
LEVELS = (2, 4, 6, 8, 10, 14, 18, 24, 30, 31, 32, 33, 34, 40, 60)
LIMIT = "arena or nesting limit at "
ORDINARY = '''@derive(std.Show, std.Eq, std.Ord)
struct P { n: u64, name: str }
@derive(std.Show)
enum E { A, B(P) }
fn main() -> u8 needs { std.sys.Stdio } fails { std.sys.IoError } {
    let p = P { n: 7, name: "seven" }
    let q = P { n: 8, name: "eight" }
    let less = p < q
    let same = p == q
    std.sys.Stdio.write_out("$less $same ${E.A} ${E.B(p)}\\n")?
    3 }
'''
EXPECTED = (3, "true false E.A E.B { 0: P { n: 7, name: seven } }\n", "")


def nested(levels, derive, use, answer=None):
    """Two equal values of structs inside each other. With `answer`, a short function of its own has the use:
    it has little room for operations and locals, so it runs out of them before the depth limit."""
    lines = [f"@derive({derive})\nstruct T0 {{ v: u64 }}"]
    lines += [f"@derive({derive})\nstruct T{i} {{ v: T{i-1}, k: u64 }}" for i in range(1, levels)]
    value = ""
    for i in range(levels):
        value = f"T{i} {{ v: {value}, k: 2 }}" if i else "T0 { v: 1 }"
    if answer:
        lines.append(f"fn short(a: T{levels-1}, b: T{levels-1}) -> {answer} {{ {use} }}")
        use = 'if short(a, b).len() > 0 { 1 } else { 0 }' if answer == "str" else "if short(a, b) { 1 } else { 0 }"
    return "\n".join(lines) + f"\nfn main() -> u8 {{\n    let a = {value}\n    let b = {value}\n    {use}\n}}\n"


# Per operation: what to derive, and a use of two equal values a and b that returns 1.
USES = {
    "show": ("std.Show", 'if "${a}${b}".len() > 0 { 1 } else { 0 }'),
    "eq": ("std.Eq", "if a == b { 1 } else { 0 }"),
    "ord": ("std.Eq, std.Ord", "if a < b { 0 } else { 1 }"),
    "short show": ("std.Show", '"$a$b"', "str"),
    "short eq": ("std.Eq", "a == b", "bool"),
    "short ord": ("std.Eq, std.Ord", "a <= b", "bool"),
}


def programs():
    for levels in LEVELS:
        for name, use in USES.items():
            yield f"{name} {levels}", nested(levels, *use)


def run(file):
    result = subprocess.run([file], capture_output=True, text=True, timeout=20)
    return result.returncode, result.stdout, result.stderr


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path, default=ROOT / "build/blood-gpu")
    parser.add_argument("--std", default="ref/blood/std")
    parser.add_argument("--processes", type=int, default=20)
    args = parser.parse_args()
    verdicts = collections.defaultdict(collections.Counter)
    problems, elf = [], set()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        sources = []
        for number, (name, text) in enumerate([*programs(), ("ordinary", ORDINARY)]):
            file = Path(tmp, f"p{number}.blood")
            file.write_text(text)
            sources.append((name, file))
        ordinary = sources.pop()
        for process in range(args.processes):
            with open(Path(tmp, "errors"), "w+") as errors, subprocess.Popen(
                    [args.gpu.resolve(), "--std", args.std, "--server"], text=True, cwd=ROOT,
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors) as server:
                read = 0
                for case in sources:
                    for name, file in (case, ordinary):
                        out = Path(tmp, "out")
                        out.unlink(missing_ok=True)
                        server.stdin.write(f"{out}\t{file}\n")
                        server.stdin.flush()
                        answer = server.stdout.readline().strip()
                        message = Path(tmp, "errors").read_text()[read:]
                        read += len(message)
                        message = message.strip()
                        after = f"process {process}, {name}, after {case[0]}"
                        if name != "ordinary":
                            verdicts[name]["compiled" if answer == "0" else message or f"answer {answer!r}"] += 1
                            if answer == "0":
                                if run(out)[0] != 1:
                                    problems.append(f"{after}: wrong result")
                            elif LIMIT not in message or out.exists():
                                problems.append(f"{after}: no clean refusal: {message[:160]!r}")
                        elif answer != "0":
                            problems.append(f"{after}: refused: {message[:160]!r}")
                        else:
                            elf.add(out.read_bytes())
                            if run(out) != EXPECTED:
                                problems.append(f"{after}: ran as {run(out)}")
                        if not answer:
                            break
                    if not answer:
                        break
                server.kill()
    for name, seen in verdicts.items():
        print(f"{name:13}", dict(seen))
        if len(seen) != 1:
            problems.append(f"{name}: the verdict changes from process to process")
    if len(elf) != 1:
        problems.append(f"{len(elf)} different files for the ordinary program")
    print(*problems[:20], sep="\n")
    print(f"{args.processes} processes, {len(verdicts)} nested programs each: {len(problems)} problems")
    return bool(problems)


if __name__ == "__main__":
    sys.exit(main())
