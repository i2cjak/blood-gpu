"""A struct that names a field twice is refused, whatever the requests before it on the same server left in memory.

Such a field is counted but gets no type. A stage that went on to read it followed an earlier request's data and ended
the server with an illegal memory access. The first round is the shortest sequence that did so."""
import argparse
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
BEFORE = [ROOT / f"tests/language/{name}.blood" for name in ("compare_nested", "contract_conditions", "long_else_chain")]


def twice(fields):
    names = [f"f{j}" for j in range(fields - 1)] + [f"f{fields // 7}"]
    return "struct S { " + ", ".join(f"{n}: u64" for n in names) + " }\npub fn main() -> u8 { 7 }\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        tmp = Path(tmp)
        requests = []
        for fields in (21, 2, 3, 5, 9, 16, 17, 22, 33, 64, 65, 21):
            bad = tmp / f"twice{fields}.blood"
            bad.write_text(twice(fields))
            requests += [(path, "0") for path in BEFORE] + [(bad, "1")]
        requests.append((BEFORE[0], "0"))
        text = "".join(f"{tmp / 'out'}\t{path}\n" for path, _ in requests)
        out = subprocess.run([ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "60", args.gpu.resolve(), "--server"],
                             input=text, capture_output=True, text=True)
        answers = out.stdout.split()
        for at, (path, expected) in enumerate(requests):
            got = answers[at] if at < len(answers) else "no answer"
            assert got == expected, f"request {at}, {path.name}: {got}, expected {expected}\n{out.stderr[-500:]}"
        print(f"field_twice_server: {len(requests)} requests on one server, {sum(e == '1' for _, e in requests)} refused as they should be")


if __name__ == "__main__":
    main()
