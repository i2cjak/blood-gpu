"""bench/gpu.sh check python3 tests/deriver_missing.py [--gpu build/blood-gpu] [--blood]
A deriver that calls a function of std which this compiler cannot compile yet: the program is refused, and the server
goes on and answers the next request. The call goes straight there, through a function value, a closure, a list and
the method of a trait. --blood builds the programs with Blood, which accepts them.
When std.perf.BenchSample.to_json compiles one day, this test needs another function: see BLOOD_LIBRARY_LOG.
"""
import argparse, re, subprocess as sp, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MISSING = "std.perf.BenchSample.to_json"
CALLS = {
    "none": '"fine"',
    "straight": f"{MISSING}(sample)",
    "value": f"apply({MISSING}, sample)",
    "closure": f"apply({{ s => {MISSING}(s) }}, sample)",
    "list": "each([sample])",
    "method": "Written.text(sample)",
}


def program(call):
    return f"""
fn apply(f: fn(std.perf.BenchSample) -> str, s: std.perf.BenchSample) -> str {{ f(s) }}
fn each(all: std.Vec<std.perf.BenchSample>) -> str {{
    let text = ""
    for s in all {{ text.push({MISSING + '(s)' if call.startswith('each') else '"x"'}) }}
    text
}}
trait Written {{ fn text(x: Self) -> str; }}
impl Written for std.perf.BenchSample {{ fn text(x: std.perf.BenchSample) -> str {{ {MISSING + '(x)' if call.startswith('Written') else '"x"'} }} }}
fn derive_t(s: std.meta.Schema) -> std.meta.DerivePlan {{
    let b = std.meta.builder(s)
    let sample = std.perf.BenchSample {{ name: "a", wall_ns: 1 }}
    let text: str = {call}
    let e = if text.len() > 0 {{ quote {{ 42 }} }} else {{ quote {{ 1 }} }}
    std.meta.emit_one(b, "val", std.meta.OverflowMode.Default, e)
}}
@deriver(derive_t)
trait T {{ fn val(x: Self) -> u64; }}
@derive(T)
struct S {{ x: u64 }}
pub fn main() -> u8 {{ T.val(S {{ x: 1 }}).to_u8() }}
"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=Path("build/blood-gpu"))
    ap.add_argument("--blood", action="store_true")
    args = ap.parse_args()
    bad = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        tmp = Path(tmp)
        if args.blood:
            (tmp / "package.blood").write_text('Package { name: "d" }\n')
            for name, call in CALLS.items():
                (tmp / "main.blood").write_text(program(call))
                r = sp.run([ROOT / ".local/blood", "--db", "db", "build", "--dev", "main", "-o", name], cwd=tmp, capture_output=True, text=True, timeout=60)
                got = r.stderr[-700:] if r.returncode else sp.run([tmp / name]).returncode
                bad += got != 42
                print("PASS" if got == 42 else "FAIL", name, got, flush=True)
            raise SystemExit(bool(bad))
        order = [n for name in CALLS if name != "none" for n in (name, "none")]
        for name, call in CALLS.items():
            (tmp / f"{name}.blood").write_text(program(call))
        asked = "".join(f"{tmp}/{k}.out\t{tmp}/{n}.blood\n" for k, n in enumerate(order))
        r = sp.run([args.gpu.resolve(), "--std", ROOT / "ref/blood/std", "--server"], input=asked, text=True, capture_output=True, timeout=100)
        codes = [int(x) for x in r.stdout.split("\n") if re.fullmatch(r"\d+", x.strip())]
        for k, name in enumerate(order):
            code = codes[k] if k < len(codes) else None
            made = tmp / f"{k}.out"
            got = (code, sp.run([made]).returncode if code == 0 else None)
            good = got == ((0, 42) if name == "none" else (1, None)) and (code == 0 or not made.exists())
            bad += not good
            print("PASS" if good else "FAIL", f"{k} {name}", "" if good else got, flush=True)
        if r.returncode or len(codes) != len(order):
            bad += 1
            print("FAIL server", r.returncode, f"{len(codes)} of {len(order)} answers", r.stderr[-300:])
    raise SystemExit(bool(bad))


if __name__ == "__main__":
    main()
