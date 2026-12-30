"""Bounded, executable Blood mutations for tests/fuzz.py --features.

Run under the shared GPU lock. The JSON report contains source and exact
output bytes (hex). Arbitrary token mutants stay compile-only in fuzz.py.
"""
from collections import Counter
import json
from pathlib import Path
import random
import subprocess as sp
import tempfile

import verify as v


def cases(seed):
    value = random.Random(seed).randint(2, 30)

    def main(body):
        return "pub fn main() -> u8 { " + body + " }\n"

    def pair(name, source, old, new, reason):
        assert source.count(old) == 1
        yield name, source, ""
        yield name + "-mutant", source.replace(old, new), reason

    yield from pair("move", main('let x = "abc"; let y = move x; y.len().to_u8()'),
                    "y.len", "x.len", "use_after_move")
    yield from pair("borrow", "fn pair(mut a: u8, mut b: u8) -> u8 { a + b }\n" +
                    main(f"let x: u8 = {value}; let y: u8 = 3; pair(mut x, mut y)"),
                    "mut y", "mut x", "aliased_call_arguments")
    yield from pair("generic", "fn id<T>(move x: T) -> T { x }\n" +
                    main(f"id<u8>({value})"), "<u8>", "<bool>", "type_mismatch")
    yield from pair("closure", main(f"let f: fn(u8) -> u8 = |x: u8| x + {value}; f(3)"),
                    "f(3)", "f(false)", "type_mismatch")
    yield from pair("failure", main("try { fail std.NotFound {} } catch { _ => 1 }"),
                    "try { fail std.NotFound {} } catch { _ => 1 }",
                    "fail std.NotFound {}", "unhandled_failure")
    yield from pair("vector", main(f"let xs: Vec<u8> = [3]; xs.push({value}); xs[1]"),
                    f"push({value})", "push(false)", "type_mismatch")
    yield from pair("stdio", (v.ROOT / "tests/hello.blood").read_text(),
                    "Hello, Blood!", f"Blood {value}!", "")
    yield from pair("defer", main(f"let x: u8 = {value}; defer x = 2; x"),
                    "x = 2", "x = false", "type_mismatch")
    for name, fixture, old, new in [
        ("payload", "language/payload", ".One(7)", f".One({value})"),
        ("match", "language/match", "score(Kind.B)", "score(Kind.A)"),
        ("service", "service", "compute(20)", f"compute({value + 20})"),
        ("slice", "slices", "a[1..3]", "a[1..2]"),
    ]:
        source = (v.ROOT / "tests" / (fixture + ".blood")).read_text()
        yield from pair(name, source, old, new, "")
    yield from pair("division", (v.ROOT / "tests/divzero.blood").read_text(),
                    "10, 0", f"{value}, 2", "")


def observe(binary):
    p = sp.run([binary], cwd=binary.parent, stdin=sp.DEVNULL,
               capture_output=True, timeout=3)
    if p.returncode < 0:
        raise RuntimeError(f"{binary.name} signal {-p.returncode}")
    return dict(exit=p.returncode, stdout=p.stdout.hex(), stderr=p.stderr.hex(),
                trap=v.trap_category(p.stderr))


def compare_features(args, request):
    root = v.BUILD / "fuzz"
    root.mkdir(parents=True, exist_ok=True)
    report = root / f"features-{args.seed}.jsonl"
    totals = Counter()
    with report.open("w") as log, report.with_suffix(".log").open("wb") as err, \
            sp.Popen([args.gpu, "--server"], stdin=sp.PIPE, stdout=sp.PIPE,
                     stderr=err) as server:
        for name, source, reason in cases(args.seed):
            with tempfile.TemporaryDirectory(dir=root) as tmp:
                folder = Path(tmp)
                file, = v.package(folder, {"main.blood": source.encode()})
                gpu = request(server, folder / "gpu", file)
                if gpu not in (0, 1):
                    server.kill()
                    raise RuntimeError(f"{name}: GPU {gpu}\n{source}")
                for mode in ("dev", "release"):
                    row = dict(name=name, mode=mode, source=source, gpu_rc=gpu)
                    try:
                        p = v.run(v.oracle(db="store_" + mode, mode=mode), folder, False)
                        diag = p.stderr.decode(errors="replace").split("\n")[0]
                        row.update(cpu_rc=p.returncode, diagnostic=diag)
                        if p.returncode != int(bool(reason)) or (reason and
                                f"rejected {reason}:" not in diag):
                            result = "invalid-oracle-fixture"
                        elif gpu != p.returncode:
                            result = "missing" if gpu else "false-accept"
                        elif gpu:
                            result = "both-reject"
                        else:
                            row["cpu"] = observe(folder / ("cpu_" + mode))
                            row["gpu"] = observe(folder / "gpu")
                            result = "match" if row["cpu"] == row["gpu"] else "runtime-diff"
                    except (sp.TimeoutExpired, OSError, RuntimeError) as exc:
                        row["error"] = str(exc)
                        result = "execution-error"
                    totals[result] += 1
                    print(json.dumps(dict(row, result=result)), file=log, flush=True)
                    if result not in ("match", "both-reject"):
                        print(name, mode, result, row.get("error", row.get("diagnostic")))
        server.stdin.close()
        if server.wait(timeout=10):
            raise RuntimeError("GPU server failed at shutdown")
    print(dict(totals), report)
    allowed = {"match", "both-reject"}
    if not args.strict:
        allowed.add("missing")
    return bool(totals.keys() - allowed)
