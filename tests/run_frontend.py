#!/usr/bin/env python3
"""Differential runner for the front-end fixture suites (ownfix, parity, modules, forms).

Compares a blood-gpu binary (default: build/blood-gpu) against .local/blood 0.0.26.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
# Resolve oracle from main repo root even when invoked from a git worktree
MAIN_ROOT = ROOT
if not (MAIN_ROOT / ".local/blood").exists():
    for parent in ROOT.parents:
        if (parent / ".local/blood").exists():
            MAIN_ROOT = parent
            break

CPU = MAIN_ROOT / ".local/blood"
DEFAULT_GPU = MAIN_ROOT / "build/blood-gpu"

for _name, _folder in dict(
    TMPDIR="tmp",
    BLOOD_CACHE_DIR="cache/blood",
    XDG_CACHE_HOME="cache",
    CUDA_CACHE_PATH="cuda",
).items():
    p = MAIN_ROOT / ".local" / _folder
    p.mkdir(parents=True, exist_ok=True)
    os.environ[_name] = str(p)

WAVE0_OWNFIX = {
    "move_once",
    "move_then_reassign",
    "move_if_both_then_reassign",
    "move_while_refill",
    "read_borrow_twice",
    "uam_basic",
    "uam_read_after_move",
    "uam_if_one_branch",
    "uam_while_loop",
    "uam_struct_literal",
    "uam_array_literal",
    "moved_read_param",
}


def collect_cases(suite: str, wave0_only: bool):
    cases = []
    lang = ROOT / "tests/language"

    if suite in ("all", "ownfix"):
        own = lang / "ownfix"
        if own.is_dir():
            for f in sorted(own.glob("*.blood")):
                if wave0_only and f.stem not in WAVE0_OWNFIX:
                    continue
                cases.append((f"ownfix/{f.stem}", [f], True, "build"))
            rej = own / "reject"
            if rej.is_dir():
                for f in sorted(rej.glob("*.blood")):
                    if wave0_only and f.stem not in WAVE0_OWNFIX:
                        continue
                    cases.append((f"ownfix/reject/{f.stem}", [f], False, "build"))

    if suite in ("all", "parity"):
        par = lang / "parity"
        if par.is_dir():
            for f in sorted(par.glob("*.blood")):
                mode = "check" if "test_body" in f.stem else "build"
                cases.append((f"parity/{f.stem}", [f], True, mode))
            rej = par / "reject"
            if rej.is_dir():
                for f in sorted(rej.glob("*.blood")):
                    mode = "check" if "test_body" in f.stem else "build"
                    cases.append((f"parity/reject/{f.stem}", [f], False, mode))
            mods = par / "modules"
            if mods.is_dir():
                for d in sorted(mods.iterdir()):
                    if d.is_dir():
                        valid = not d.name.endswith("_reject")
                        cases.append((f"parity/modules/{d.name}", sorted(d.glob("*.blood")), valid, "build"))

    if suite in ("all", "forms"):
        forms = ROOT / "tests/forms"
        if forms.is_dir():
            for f in sorted(forms.glob("*.blood")):
                cases.append((f"forms/{f.stem}", [f], True, "build"))
            rej = forms / "reject"
            if rej.is_dir():
                for f in sorted(rej.glob("*.blood")):
                    mode = "check" if f.stem.startswith("test_") else "build"
                    cases.append((f"forms/reject/{f.stem}", [f], False, mode))

    return cases


def setup_pkg(folder: Path, sources: list[Path]) -> list[Path]:
    sp.run(["git", "init", "-q", folder], check=True)
    (folder / "package.blood").write_text('Package { name: "demo" }\n')
    out = []
    for s in sources:
        dst = folder / s.name
        dst.write_bytes(s.read_bytes())
        out.append(dst)
    return out


def run_oracle(folder: Path, mode: str):
    cmd = [str(CPU), "--db", "db", "check"] if mode == "check" else [str(CPU), "--db", "db", "build", "--dev", "main", "-o", "cpu_dev"]
    return sp.run(cmd, cwd=folder, capture_output=True, text=True, timeout=60)


def main():
    ap = argparse.ArgumentParser(description="Front-end differential test runner")
    ap.add_argument("--gpu", type=Path, default=DEFAULT_GPU, help="Path to blood-gpu binary")
    ap.add_argument("--suite", choices=["all", "ownfix", "parity", "forms"], default="all")
    ap.add_argument("--wave0", action="store_true", help="Only run Wave 0 ownfix cases")
    ap.add_argument("--filter", type=str, default=None, help="Substring filter on case name")
    ap.add_argument("--skip-oracle", action="store_true", help="Skip re-running CPU oracle (use expected accept/reject)")
    ap.add_argument("--json", type=Path, default=None, help="Write JSON summary")
    args = ap.parse_args()

    if not args.gpu.exists():
        sys.exit(f"blood-gpu binary not found: {args.gpu}")

    cases = collect_cases(args.suite, args.wave0)
    if args.filter:
        cases = [c for c in cases if args.filter in c[0]]

    server = sp.Popen([str(args.gpu), "--server"], text=True, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE)
    results = []
    passed = 0
    try:
        for name, sources, expect_ok, mode in cases:
            with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as work:
                folder = Path(work)
                files = setup_pkg(folder, sources)

                cpu_ok = expect_ok
                cpu_rc = 0 if expect_ok else 1
                if not args.skip_oracle:
                    cpu = run_oracle(folder, mode)
                    cpu_rc = cpu.returncode
                    cpu_ok = cpu_rc == 0
                    if cpu_ok != expect_ok:
                        print(f"[ORACLE-DRIFT] {name}: expected ok={expect_ok} got cpu_rc={cpu_rc}")

                gpu_out = folder / "gpu"
                server.stdin.write("\t".join(map(str, ["--check" if mode == "check" else gpu_out, *files])) + "\n")
                server.stdin.flush()
                line = server.stdout.readline().strip()
                if not line:
                    raise RuntimeError(f"blood-gpu --server exited unexpectedly on {name}")
                gpu_rc = int(line)

                if not expect_ok:
                    ok = gpu_rc == 1 and not gpu_out.exists()
                    detail = "rejected" if ok else f"FALSE-ACCEPT (gpu_rc={gpu_rc})"
                else:
                    if gpu_rc != 0 or gpu_out.exists() != (mode == "build"):
                        ok = False
                        detail = f"gpu_compile_fail (gpu_rc={gpu_rc})"
                    elif mode == "check":
                        ok = True
                        detail = "gpu_checked"
                    else:
                        g_run = sp.run([str(gpu_out)], cwd=folder, capture_output=True, timeout=15)
                        if not args.skip_oracle and (folder / "cpu_dev").exists():
                            c_run = sp.run([str(folder / "cpu_dev")], cwd=folder, capture_output=True, timeout=15)
                            ok = (g_run.returncode == c_run.returncode and g_run.stdout == c_run.stdout)
                            detail = f"rc={g_run.returncode}" if ok else f"DIFF cpu={c_run.returncode} gpu={g_run.returncode}"
                        else:
                            ok = g_run.returncode >= 0
                            detail = f"rc={g_run.returncode}"

                if ok:
                    passed += 1
                tag = "PASS" if ok else "FAIL"
                print(f"[{tag:4s}] {name:42s} {detail}", flush=True)
                results.append(dict(name=name, ok=ok, expect_ok=expect_ok, gpu_rc=gpu_rc, detail=detail))
    finally:
        server.stdin.close()
        server.wait(timeout=10)

    print(f"\nFixture runner: {passed}/{len(results)} passed ({len(results) - passed} failed)")
    if args.json:
        args.json.write_text(json.dumps(dict(passed=passed, total=len(results), results=results), indent=2) + "\n")
    sys.exit(0 if passed == len(results) else 1)


if __name__ == "__main__":
    main()
