"""Compare shuffled enum dependencies with a baseline and Blood check."""
import argparse
from pathlib import Path
import random
import subprocess
import tempfile

from ownership.check import oracle


def program(seed, length, linear, cycles):
    rng = random.Random(seed)
    lines = ["linear struct Tok { id: u64 }", "enum E0 { Empty }",
             "struct Box<T> { x: T }", "struct Phantom<T> { n: u64 }",
             "enum G<T> { Item(T), Off }", "struct S { x: E0 }"]
    leaf = rng.randrange(length)
    for i in range(length):
        fields = [f"D{i+1}" if i+1 < length else "u64"]
        if linear and i == leaf:
            fields.append(rng.choice(["Tok", "Option<Tok>", "(Tok,u64)", "[Tok; 1]",
                                      "Box<Option<Tok>>", "G<Tok>"]))
        options = ["E0", "u64", "Option<E0>", "(E0,u64)", "[E0; 2]", "S",
                   "Box<E0>", "G<Option<u64>>", "Phantom<Tok>"]
        if cycles:
            options.append(f"D{rng.randrange(i+1)}")
        fields.extend(rng.choices(options, k=rng.randint(0, 6-len(fields))))
        rng.shuffle(fields)
        lines.append(f"enum D{i} {{ N({', '.join(fields)}), Off }}")
    lines.extend(["fn probe(move x: D0) {}", "pub fn main() -> u8 { 7 }"])
    return "\n".join(lines) + "\n"


def verdicts(binary, cases, folder, *options):
    requests = []
    for i, (_, code, _) in enumerate(cases):
        src = folder / f"{i}.blood"
        src.write_text(code)
        requests.append(f"{folder}/out\t{src}\n")
    proc = subprocess.run([binary, *options, "--server"], input="".join(requests), text=True,
                          capture_output=True, timeout=360)
    if proc.returncode or "out of memory" in proc.stderr or "bad_alloc" in proc.stderr:
        raise RuntimeError(f"{binary} server exit {proc.returncode}: {proc.stderr[-1000:]}")
    diagnostics = iter(proc.stderr.splitlines())
    answers = []
    for line in proc.stdout.splitlines():
        if line == "0":
            answers.append("accept")
        elif line == "1":
            error = next(diagnostics)
            answers.append("linear_not_consumed" if "linear value not consumed" in error else error)
        else:
            raise ValueError(line)
    if len(answers) != len(cases) or next(diagnostics, None):
        raise ValueError("missing or extra server replies")
    return answers


def order_cases(seed):
    rng = random.Random(seed)
    for kind in ["std.Vec<B>", "buf<B>", "[B; 1]", "Option<B>", "B", "[B]"]:
        for leaf in ("u64", "Tok"):
            declarations = ["linear struct Tok { n: u64 }",
                            f"enum A {{ Branch({kind}), Empty }}",
                            f"enum B {{ Back(A), End({leaf}) }}"]
            suffix = "fn probe(move x: A) {}\npub fn main() -> u8 { 7 }\n"
            name = f"cycle-{kind}-{leaf}"
            expected = oracle((name, "", "\n".join(declarations) + "\n" + suffix))
            if expected not in ("accept", "linear_not_consumed"):
                raise ValueError((name, expected))
            for i, lines in enumerate([declarations, declarations[::-1], rng.sample(declarations, 3)]):
                yield f"{name}-{i}", "\n".join(lines) + "\n" + suffix, expected


def stress(args, folder):
    # 9,997 enums, one linear struct and two functions.
    suffix = "fn probe(move x: D0) {}\npub fn main() -> u8 { 7 }\n"
    rng = random.Random(args.seed)
    long = []
    for leaf, expected in [("u64", "accept"), ("Tok", "linear_not_consumed")]:
        declarations = ["linear struct Tok { id: u64 }"]
        declarations.extend(f"enum D{i} {{ N(D{i+1}), Off }}" for i in range(9996))
        declarations.append(f"enum D9996 {{ N({leaf}), Off }}")
        for i, lines in enumerate([declarations, declarations[::-1], rng.sample(declarations, len(declarations))]):
            long.append((f"long-{leaf}-{i}", "\n".join(lines) + "\n" + suffix, expected))
    controls = long[:3]
    if verdicts(args.baseline, controls, folder) != ["accept"] * len(controls):
        raise ValueError("baseline refused a long control")
    cycles = list(order_cases(args.seed))
    for turn in range(20):
        cases = long + cycles
        actual = verdicts(args.gpu, cases, folder, "--std", "ref/blood/std")
        failures = [(name, expected, got) for (name, _, expected), got in zip(cases, actual)
                    if expected != got]
        if failures:
            raise ValueError((turn, failures))
    print("20 servers passed original, reversed and shuffled chains and cycles")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", required=True)
    parser.add_argument("--baseline", required=True)
    parser.add_argument("--count", type=int, default=2000)
    parser.add_argument("--oracle", type=int, default=40)
    parser.add_argument("--seed", type=int, default=197031)
    parser.add_argument("--stress", action="store_true")
    args = parser.parse_args()
    rng = random.Random(args.seed)
    cases = []
    for i in range(args.count):
        length = 500 if i == 0 else rng.randint(1, 500 if i % 20 == 0 else 24)
        code = program(args.seed+i, length, False, True)
        cases.append((f"chain-{i}", code, "accept"))
    with tempfile.TemporaryDirectory(dir="build") as temp:
        folder = Path(temp)
        if args.stress:
            stress(args, folder)
        baseline = verdicts(args.baseline, cases, folder)
        for i in range(args.oracle):
            name = f"sample-{i}"
            code = program(args.seed+i, rng.randint(1, 6), i % 3 != 0, False)
            expected = oracle((name, "", code))
            if expected not in ("accept", "linear_not_consumed"):
                raise ValueError((name, expected, code))
            cases.append((name, code, expected))
        actual = verdicts(args.gpu, cases, folder)
        bad = []
        for i, (name, code, expected) in enumerate(cases):
            if i < len(baseline) and baseline[i] != "accept":
                expected = baseline[i]
            if actual[i] != expected:
                bad.append((name, expected, actual[i]))
                if len(bad) <= 2:
                    print(bad[-1], code[:900])
        print(f"seed {args.seed}, {baseline.count('accept')}/{args.count} accepted by baseline,"
              f" {args.oracle} oracle cases, {len(bad)} differences", bad[:10])
        if bad or baseline.count("accept") != args.count:
            raise SystemExit(1)


if __name__ == "__main__":
    main()
