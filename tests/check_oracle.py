"""Compare build and check diagnostics against Blood 0.0.26 in isolated packages."""
import argparse
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as v

MAIN = "pub fn main() -> u8 { 0 }\n"


# Test titles and ordinary declarations occupy one namespace. A package may
# split that namespace across files. Check both source orders and decoded labels.
TITLES = {
    "function": ('test "abc" {} fn abc() {}', False),
    "reverse": ('fn abc() {} test "abc" {}', False),
    "escaped": (r'test "abc" {} test "\x61bc" {}', False),
    "raw": ('test "abc" {} test r#"abc"# {}', False),
    "unicode": (r'test "π" {} test "\u{3c0}" {}', False),
    "dollar": ('test "x$$y" {} test "x$y" {}', False),
    "case": ('test "a" {} test "A" {}', True),
    "empty": ('test "" {} test "" {}', True),
    "spaces": ('test "a" {} test "a " {}', True),
    "different": ('namespace a; test "same" {}|namespace b; test "same" {}', True),
    "files": ('test "same" {}|test "same" {}', False),
}


def cases():
    for label, (source, _) in TITLES.items():
        yield "title/" + label, [MAIN, *source.split("|")]
    yield "title/call", 'test "abc" {} pub fn main() { abc() }'
    for fixture in ("forms/reject/test_bad_type", "language/parity/reject/test_body_bad_type",
                    "forms/test_valid_body", "forms/reject/test_bad_syntax"):
        yield fixture, Path(f"tests/{fixture}.blood").read_text()
    for label, body in {
        "valid": "let x: u64 = 1; assert x == 1",
        "unknown": "missing()",
        "bad_type": "let n: u8 = true",
        "bad_arg": "take(true)",
        "bad_arity": "take(1, 2)",
        "bad_assert": "assert 3u64",
        "bad_method": "let n = 1u64; n.nonexistent()",
        "moved": "let n = 1u64; let m = move n; take(n)",
        "closure_ok": "let f: fn(u64) -> u64 = { x => x + 1 }; take(f(2))",
        "closure_type": "let f: fn(u64) -> u64 = { x => true }; take(f(2))",
        "closure_unknown": "let f: fn(u64) -> u64 = { x => missing(x) }; take(f(2))",
        "closure_capture": "let n = 1u64; let f: fn(u64) -> u64 = { x => x + n }; take(f(2))",
    }.items():
        for kind, head in (("test", 'test "probe"'), ("unused", "fn unused()")):
            yield f"{kind}/{label}", MAIN + "fn take(n: u64) {}\n" + head + " { " + body + " }\n"
        yield f"called/{label}", (
            "pub fn main() -> u8 { called(); 0 }\nfn take(n: u64) {}\nfn called() { " + body + " }\n")
    yield "test/no_main", 'test "alone" { assert true }\n'
    yield "test/bad_no_main", 'test "alone" { let n: u64 = false }\n'
    yield "test/duplicate", MAIN + 'test "same" {}\ntest "same" {}\n'
    yield "test/tail", MAIN + 'test "value" { 3u64 }\n'
    yield "test/unknown_after_type", MAIN + 'test "order" { let a: u64 = true; missing() }\n'


def verdict(cmd, folder):
    result = v.run(cmd, folder, check=False)
    if result.returncode == 0:
        return "ok"
    message = (result.stderr + result.stdout).decode()
    if result.returncode == 1 and "expected exactly one build entry: main" in message:
        return "no_main"
    reason = re.search(r"(?:rejected|unsupported) (\w+)", message)
    if result.returncode != 1 or not reason:
        raise RuntimeError(message[:500])
    return reason[1]


# Oracle diagnostic categories for the shared bodies when checked or reached.
REASONS = {
    "valid": "ok", "unknown": "unbound_name", "bad_type": "type_mismatch",
    "bad_arg": "type_mismatch", "bad_arity": "argument_arity_mismatch",
    "bad_assert": "type_mismatch", "bad_method": "dot_call", "moved": "use_after_move",
    "closure_ok": "ok", "closure_type": "type_mismatch", "closure_unknown": "unbound_name",
    "closure_capture": "closure",
}
SPECIAL = {
    "forms/reject/test_bad_type": ("ok", "type_mismatch"),
    "language/parity/reject/test_body_bad_type": ("ok", "type_mismatch"),
    "forms/test_valid_body": ("ok", "ok"),
    "forms/reject/test_bad_syntax": ("syntax_error", "syntax_error"),
    "test/no_main": ("no_main", "ok"),
    "test/bad_no_main": ("no_main", "type_mismatch"),
    "test/duplicate": ("duplicate_definition", "duplicate_definition"),
    "test/tail": ("ok", "type_mismatch"),
    "test/unknown_after_type": ("unbound_name", "unbound_name"),
}


def expected(label):
    if label == "title/call":
        return "construct", "construct"
    if label.startswith("title/"):
        ok = TITLES[label[6:]][1]
        return ("ok" if ok else "duplicate_definition",) * 2
    if label in SPECIAL:
        return SPECIAL[label]
    kind, name = label.split("/")
    reason = REASONS[name]
    return (reason if kind == "called" or reason == "unbound_name" else "ok", reason)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, help="also compare a --check capable GPU server")
    parser.add_argument("--titles", action="store_true", help="only compare test name collisions")
    parser.add_argument("--build-only", action="store_true", help="target a GPU binary without --check")
    args = parser.parse_args()
    v.BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=v.BUILD) as tmp:
        root = Path(tmp)
        requests, results = [], []
        for i, (label, text) in enumerate(cases()):
            if args.titles and not (label.startswith("title/") or label == "test/duplicate"):
                continue
            work = root / str(i)
            parts = [text] if isinstance(text, str) else text
            files = v.package(work, {("main" if not j else f"unit{j}") + ".blood": part.encode()
                                     for j, part in enumerate(parts)})
            build = verdict(v.oracle(), work)
            check = verdict([v.CPU, "--db", "store", "check"], work)
            print(label, build, check)
            if (build, check) != expected(label):
                raise RuntimeError(f"{label}: expected {expected(label)}, got {(build, check)}")
            for target, reason in (("out", build), ("--check", check)):
                if args.build_only and target == "--check":
                    continue
                requests.append("\t".join([target, *map(str, files)]) + "\n")
                results.append((label, target, reason))
        print(f"{len(results)} upstream verdicts confirmed", flush=True)
        if not args.gpu:
            return
        cmd = [v.ROOT / "bench/gpu.sh", "check", "timeout", "-s", "KILL", "30",
               args.gpu.resolve(), "--server"]
        run = subprocess.run(cmd, input="".join(requests), cwd=root, capture_output=True,
                             text=True, check=True)
        misses = 0
        for (label, target, reason), code in zip(results, run.stdout.splitlines(), strict=True):
            if code != ("0" if reason == "ok" else "1"):
                print(f"FAIL {label} {target}: upstream {reason}, GPU exit {code}")
                misses += 1
        print(f"{len(results) - misses}/{len(results)} GPU verdicts matched")
        if misses:
            sys.exit(1)


if __name__ == "__main__":
    main()
