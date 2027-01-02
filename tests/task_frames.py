"""python3 tests/task_frames.py --gpu BINARY

Exercise each public task path that creates a scope. Check the gaps
against Blood too, since a successful compile alone used to hide a crash.
"""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

WORKING = {
    "scope": "scope { if std.tasks.scope_token().is_cancelled() { 1u8 } else { 42u8 } }",
    "fork": "scope { let t = fork { 42u8 }; t.join_ok() }",
    "race": "race { 42u8, 42u8 }",
    "race_ok": "race_ok { 42u8, 42u8 }",
    "all": "let (a,b) = all { 40u8, 2u8 }; a+b",
    "timeout": "try { with_timeout(std.time.seconds(2)) { 42u8 } } catch { std.tasks.Timeout { .. } => 1u8 }",
    "parallel_for": "std.tasks.parallel_for(2u64, |i: u64| -> () { assert i < 2u64 }); 42u8",
    "par_for": "let xs: Vec<u8> = [42u8]; std.tasks.par_for(xs.view_of(), |x: u8| -> () { assert x == 42u8 }); 42u8",
    "par_map": "let xs: Vec<u8> = [42u8]; let r = std.tasks.par_map(xs.view_of(), |x: u8| -> u8 { x }); r[0]",
    "par_for_chunks_mut": "let xs: [u64; 1] = [1]; std.tasks.par_for_chunks_mut<u64>(mut xs, 1, |i: u64, mut part: [u64]| -> () { part[0] = 42 }); xs[0].to_u8()",
    "run_workers": "let xs = std.tasks.run_workers<u8>(2) { i => 42u8 }; xs[0]",
}
GAPS = {
    "for_n_bounded": "let xs = std.tasks.for_n_bounded<u8>(4, 4) { i => 42u8 }; xs[0]",
    "par_map_dynamic": "let xs: Vec<u8> = [42u8,42u8]; let r = std.tasks.par_map_dynamic<u8,u8>(xs.view_of(), 1, |x: u8| -> u8 { x }); r[0]",
    "all_n": "let r = std.tasks.all_n<u8,u64>(4,4) { i => Result<u8,u64>.Ok { value: 42u8 } }; match r { .Ok(v) => v[0], .Err(_) => 0u8 }",
    "race_n_ok": "let r = std.tasks.race_n_ok<u8,u64>(4,4) { i => Result<u8,u64>.Ok { value: 42u8 } }; match r { .Ok(v) => v, .Err(_) => 0u8 }",
}


def cases():
    for provider in ("PoolTasks", "Tasks.Deterministic"):
        for name, body in {**WORKING, **GAPS}.items():
            yield provider + "/" + name, f"""fn run_case() -> u8 needs {{ std.tasks.Tasks }} {{ {body} }}
fn main() -> u8 {{ provide {{ std.tasks.Tasks = std.tasks.{provider} }} {{ run_case() }} }}
""", name in GAPS
    # Direct construction of a frame is sealed. Even obtaining a frame to
    # call its token method or the raw scheduler operations must fail.
    for name, action in {
        "token": "let _ = f.token()",
        "service_token": "let _ = std.tasks.Tasks.token(f)",
        "yield": "let _ = std.tasks.Tasks.yield_now(f)",
        "fork": "let t = std.tasks.Tasks.fork(f, || -> () {}); t.join_ok()",
        "exit": "std.tasks.Tasks.scope_exit(f)",
    }.items():
        yield "raw/" + name, f"""fn main() -> u8 {{
    provide {{ std.tasks.PoolTasks }} {{
        let f = std.tasks.Tasks.scope_enter(std.tasks.Tasks.scope_context(.None), .None)
        {action}
        42u8
    }}
}}
""", True
    for suffix in ("pool1", "pool4", "det1", "det4"):
        name = "for_n_unordered_" + suffix
        yield name, (ROOT / f"tests/with_std/gaps/accept/{name}.blood").read_text(), True


def answer(exe):
    return subprocess.run([exe], capture_output=True, timeout=10).returncode


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpu", type=Path, default=ROOT / "build/blood-gpu")
    gpu = parser.parse_args().gpu.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        rows = []
        for name, source, gap in cases():
            folder = Path(tmp) / name
            V.package(folder, {"main.blood": source.encode()})
            rows.append((name, folder, gap))
        requests = "".join(f"{d}/gpu\t{d}/main.blood\n" for _, d, _ in rows)
        server = subprocess.run(["bash", ROOT / "bench/gpu.sh", "check", gpu, "--std", V.library(), "--server"], input=requests,
                                capture_output=True, text=True, timeout=1800, check=True)
        codes = re.findall(r"^\d+$", server.stdout, re.M)
        if len(codes) != len(rows):
            sys.exit(server.stderr)
        bad = 0
        for (name, folder, gap), code in zip(rows, codes):
            results = []
            for mode in ("dev", "release"):
                built = V.run(V.oracle(db="store_" + mode, mode=mode), folder, False)
                results.append("reject" if built.returncode else answer(folder / ("cpu_" + mode)))
            got = "reject" if code == "1" else answer(folder / "gpu") if code == "0" else "error"
            expected = "reject" if name.startswith("raw/") else 42
            ok = results == [expected, expected] and got == ("reject" if gap else 42)
            print(name, "Blood", *results, "GPU", got, "ok" if ok else "FAIL", flush=True)
            bad += not ok
        sys.exit(bool(bad))


if __name__ == "__main__":
    main()
