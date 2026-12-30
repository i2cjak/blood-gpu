#!/usr/bin/env python3
"""Upstream Blood stdlib/examples/apps blocker audit and backend differential runner.

Usage:
  python3 tools/std_audit.py --audit              # Scan ref/blood/{examples,std,apps} & emit report
  python3 tools/std_audit.py --verify             # Run tests/std_ladder/ differential ladder
  python3 tools/std_audit.py --verify --llvm      # Also cross-check against --release (LLVM)
  python3 tools/std_audit.py --verify --oracle-only  # Verify all tests/std_ladder/ compile & run on .local/blood
"""
from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import subprocess as sp
import sys
import tempfile
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
DEFAULT_GPU = BUILD / "blood-gpu"
CPU = ROOT / ".local/blood"
GPU_LOCK = ROOT / ".local/gpu.lock"
OUT_DIR = ROOT / "tests/std_ladder"

for _name, _folder in dict(
    TMPDIR="tmp",
    BLOOD_CACHE_DIR="cache/blood",
    XDG_CACHE_HOME="cache",
    CUDA_CACHE_PATH="cuda",
).items():
    p = ROOT / ".local" / _folder
    p.mkdir(parents=True, exist_ok=True)
    os.environ[_name] = str(p)

TRAP_RE = re.compile(rb"blood trap:\s*([a-z0-9_]+)")

# Feature detectors split into the backend (lowering/ABI/x86/runtime) vs the frontend (parser/types).
BACKEND_PATTERNS: dict[str, re.Pattern[str]] = {
    "int_widths_narrow": re.compile(r"\b(u16|u32|i8|i16|i32|usize|isize)\b"),
    "float_f32_f64": re.compile(r"\b(f32|f64)\b|\d+\.\d+(f32|f64)?\b"),
    "bitwise_shift": re.compile(r"(<<|>>|(?<!&)&(?!&)|(?<!\|)\|(?!\|)|\^|~)"),
    "option_and_coalesce": re.compile(r"\bOption\s*<|\?\?|\bSome\s*\(|\bNone\b"),
    "typed_fails_try_catch": re.compile(r"\bfails\s*\{|\bfail\s+|\btry\s*\{|\bcatch\s*\{"),
    "defer_errdefer": re.compile(r"\b(defer|errdefer)\b"),
    "closures": re.compile(r"\{\s*[A-Za-z_][A-Za-z0-9_,\s]*=>"),
    "generics_mono": re.compile(r"\b(fn|struct|enum)\s+[A-Za-z0-9_.]+\s*<"),
    "mut_aggregate_or_index": re.compile(r"\bmut\s+[A-Za-z_]|\.[A-Za-z_][A-Za-z0-9_]*\s*=\s*[^=]"),
    "compound_assign": re.compile(r"(\+=|-=|\*=|/=|%=|&=|\|=|\^=|<<=|>>=)"),
    "collections_vec_map_buf": re.compile(r"\b(Vec|Map|buf)\s*<|\b(Vec|Map)\."),
    "multi_op_service_layer": re.compile(r"\b(service|layer)\s+[A-Za-z0-9_.]+|\bprovide\s*\{"),
    "sys_stdio_fs_env": re.compile(r"\bstd\.sys\.(Stdio|Fs|Env|MemFs|Process|Net)\b"),
    "intrinsic_call": re.compile(r"@intrinsic\(\"([^\"]+)\"\)"),
    "extern_service": re.compile(r"\bextern\s+service\b"),
    "tuples": re.compile(r"->\s*\([^)]+,[^)]+\)"),
}

FRONTEND_PATTERNS: dict[str, re.Pattern[str]] = {
    "trait_or_impl": re.compile(r"^\s*(pub\s+)?(trait|impl)\b", re.M),
    "derive_attr": re.compile(r"@derive\("),
    "method_call_syntax": re.compile(r"[A-Za-z0-9_)\]]\.[a-z_][A-Za-z0-9_]*\s*\("),
    "dot_variant_shorthand": re.compile(r"(?<![A-Za-z0-9_])\.[A-Z][A-Za-z0-9_]*\b"),
    "loop_expr_or_for_in": re.compile(r"\bloop\s*\(|\bfor\s+[A-Za-z_]+\s+in\s+(?!\d+\.\.)"),
    "struct_update_or_rest": re.compile(r"\.\.[A-Za-z_}]"),
    "move_param": re.compile(r"\bmove\s+[A-Za-z_]"),
    "test_block": re.compile(r'^\s*test\s+"', re.M),
    "requires_contract": re.compile(r"\brequires\b"),
    "namespace_decl": re.compile(r"^\s*namespace\s+", re.M),
}

CORE_STD_FILES = [
    "ref/blood/std/core.blood",
    "ref/blood/std/num.blood",
    "ref/blood/std/bits.blood",
    "ref/blood/std/slice.blood",
    "ref/blood/std/text.blood",
    "ref/blood/std/vec.blood",
    "ref/blood/std/map.blood",
    "ref/blood/std/bytes.blood",
    "ref/blood/std/io/lib.blood",
    "ref/blood/std/sys/env.blood",
    "ref/blood/std/sys/fs.blood",
    "ref/blood/std/sys/host.blood",
    "ref/blood/std/os/unix.blood",
    "ref/blood/std/rt/sys.blood",
    "ref/blood/std/rt/io.blood",
    "ref/blood/std/rt/args.blood",
]

SAMPLE_APP_FILES = [
    "ref/blood/apps/bwc/main.blood",
    "ref/blood/apps/bwc/count.blood",
    "ref/blood/apps/blood-loc/main.blood",
    "ref/blood/apps/bcsv/main.blood",
    "ref/blood/apps/bsort/main.blood",
    "ref/blood/apps/bhash/main.blood",
]


def strip_comments(src: str) -> str:
    return re.sub(r"//[^\n]*", "", src)


def probe_gpu_compile(gpu_bin: Path, files: list[Path]) -> dict[str, str]:
    """Run blood-gpu --server on each file under GPU lock to capture exact error quickly."""
    out: dict[str, str] = {}
    if not gpu_bin.exists():
        return {str(f.relative_to(ROOT)): "missing build/blood-gpu" for f in files}
    GPU_LOCK.parent.mkdir(parents=True, exist_ok=True)
    with open(GPU_LOCK, "w") as lockf:
        fcntl.flock(lockf, fcntl.LOCK_EX)
        with tempfile.TemporaryDirectory(dir=BUILD) as work:
            tmp_out = Path(work) / "out.bin"
            err_log = Path(work) / "server.err"
            with open(err_log, "w+") as ef:
                srv = sp.Popen(
                    [str(gpu_bin), "--server"],
                    cwd=ROOT,
                    text=True,
                    stdin=sp.PIPE,
                    stdout=sp.PIPE,
                    stderr=ef,
                )
                assert srv.stdin and srv.stdout
                try:
                    for f in files:
                        ef.seek(0, os.SEEK_END)
                        pos = ef.tell()
                        if tmp_out.exists():
                            tmp_out.unlink()
                        srv.stdin.write(f"{tmp_out}\t{f}\n")
                        srv.stdin.flush()
                        rc_line = srv.stdout.readline().strip()
                        rc = int(rc_line) if rc_line else -1
                        if rc == 0:
                            out[str(f.relative_to(ROOT))] = "OK"
                            continue
                        ef.flush()
                        ef.seek(pos)
                        msg = ef.read().strip().splitlines()
                        first = msg[0] if msg else f"rc={rc}"
                        m = re.search(r"at byte (\d+)", first)
                        if m:
                            off = int(m.group(1))
                            raw = f.read_bytes()
                            line_no = raw[:off].count(b"\n") + 1
                            ls = raw.rfind(b"\n", 0, off) + 1
                            le = raw.find(b"\n", off)
                            if le < 0:
                                le = len(raw)
                            snip = raw[ls:le].decode("utf-8", errors="replace").strip()[:64]
                            first = f"{first} (L{line_no}: `{snip}`)"
                        out[str(f.relative_to(ROOT))] = first
                finally:
                    srv.terminate()
                    srv.wait(timeout=5)
    return out


def run_audit(gpu_bin: Path) -> None:
    examples = sorted(
        p for p in (ROOT / "ref/blood/skills/blood/examples").rglob("*.blood")
    )
    std_files = [ROOT / p for p in CORE_STD_FILES if (ROOT / p).exists()]
    app_files = [ROOT / p for p in SAMPLE_APP_FILES if (ROOT / p).exists()]

    groups = [("examples", examples), ("core_std", std_files), ("apps", app_files)]
    all_files = [f for _, fs in groups for f in fs]
    gpu_errs = probe_gpu_compile(gpu_bin, all_files)

    backend_counts = Counter()
    frontend_counts = Counter()
    backend_by_group: dict[str, Counter] = defaultdict(Counter)
    intrinsics_core = Counter()
    file_rows = []

    for group, fs in groups:
        for f in fs:
            rel = str(f.relative_to(ROOT))
            txt = f.read_text(errors="replace")
            code = strip_comments(txt)
            backend_hits = [k for k, pat in BACKEND_PATTERNS.items() if pat.search(code)]
            frontend_hits = [k for k, pat in FRONTEND_PATTERNS.items() if pat.search(code)]
            intrs = re.findall(r'@intrinsic\("([^"]+)"\)', code)
            for k in backend_hits:
                backend_counts[k] += 1
                backend_by_group[group][k] += 1
            for k in frontend_hits:
                frontend_counts[k] += 1
            for name in intrs:
                intrinsics_core[name] += 1
            file_rows.append(
                dict(
                    group=group,
                    path=rel,
                    lines=txt.count("\n"),
                    gpu_status=gpu_errs.get(rel, ""),
                    backend_blockers=backend_hits,
                    frontend_blockers=frontend_hits,
                    intrinsics=sorted(set(intrs)),
                )
            )

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    report = dict(
        summary=dict(
            files_scanned=len(all_files),
            gpu_ok=sum(1 for r in file_rows if r["gpu_status"] == "OK"),
            backend_ranked=backend_counts.most_common(),
            frontend_ranked=frontend_counts.most_common(),
            backend_by_group={g: c.most_common() for g, c in backend_by_group.items()},
            core_intrinsics_top=intrinsics_core.most_common(40),
        ),
        files=file_rows,
    )
    (OUT_DIR / "audit_report.json").write_text(json.dumps(report, indent=2) + "\n")

    md = ["# Upstream Blocker Audit\n"]
    md.append(
        f"Scanned **{len(all_files)}** upstream files "
        f"({len(examples)} examples, {len(std_files)} core stdlib, {len(app_files)} apps). "
        f"Current `build/blood-gpu` compiles **{report['summary']['gpu_ok']}/{len(all_files)}**.\n"
    )
    md.append("## Backend blockers (Lowering / ABI / x86-64 / Runtime)\n")
    md.append("| Feature | Total Files | Examples | Core Std | Apps |")
    md.append("|---|---:|---:|---:|---:|")
    for k, total in backend_counts.most_common():
        md.append(
            f"| `{k}` | {total} | {backend_by_group['examples'][k]} | "
            f"{backend_by_group['core_std'][k]} | {backend_by_group['apps'][k]} |"
        )
    md.append("\n## Frontend dependencies (Parser / Types)\n")
    md.append("| Feature | Files |")
    md.append("|---|---:|")
    for k, total in frontend_counts.most_common():
        md.append(f"| `{k}` | {total} |")
    md.append("\n## Upstream Examples Current `blood-gpu` Status\n")
    md.append("| File | Lines | `blood-gpu` result | backend features |")
    md.append("|---|---:|---|---|")
    for r in file_rows:
        if r["group"] != "examples":
            continue
        md.append(
            f"| `{r['path']}` | {r['lines']} | {r['gpu_status']} | "
            f"{', '.join(r['backend_blockers']) or 'none'} |"
        )
    md.append("\n## Core Stdlib Intrinsics Needed (Top 30)\n")
    md.append(
        ", ".join(f"`{k}` ({v})" for k, v in intrinsics_core.most_common(30)) + "\n"
    )
    (OUT_DIR / "audit_report.md").write_text("\n".join(md) + "\n")
    print(f"Wrote {OUT_DIR / 'audit_report.md'} and {OUT_DIR / 'audit_report.json'}")
    print("\nTop backend blockers:")
    for k, total in backend_counts.most_common(12):
        print(
            f"  {k:26s} total={total:2d} (ex={backend_by_group['examples'][k]:2d}, "
            f"std={backend_by_group['core_std'][k]:2d}, app={backend_by_group['apps'][k]:2d})"
        )


def package_dir(folder: Path, sources: dict[str, bytes]) -> list[Path]:
    sp.run(["git", "init", "-q", folder], check=True)
    (folder / "package.blood").write_text('Package { name: "demo" }\n')
    files = []
    for name, data in sources.items():
        f = folder / name
        f.write_bytes(data)
        files.append(f)
    return files


def run_cmd(args: list[str], cwd: Path) -> sp.CompletedProcess[bytes]:
    return sp.run(args, cwd=cwd, capture_output=True, timeout=120, check=False)


def trap_cat(stderr: bytes) -> str:
    m = TRAP_RE.search(stderr)
    return m.group(1).decode() if m else ""


def detect_entry(src: str) -> str:
    m = re.search(r"^\s*namespace\s+([A-Za-z0-9_.]+)", src, re.M)
    return f"{m.group(1)}.main" if m else "main"


def run_verify(
    gpu_bin: Path, tier: int | None, check_llvm: bool, oracle_only: bool
) -> int:
    cases: list[tuple[str, Path]] = []
    if tier is None or tier == 0:
        cases.append(("tier0/upstream_hello", ROOT / "ref/blood/skills/blood/examples/hello.blood"))
    for td in sorted(OUT_DIR.glob("tier*")):
        if not td.is_dir():
            continue
        tnum = int(td.name.replace("tier", ""))
        if tier is not None and tnum != tier:
            continue
        for f in sorted(td.glob("*.blood")):
            cases.append((f"{td.name}/{f.stem}", f))

    if not cases:
        print("No test cases found in tests/std_ladder/tier*/")
        return 1

    results = []
    GPU_LOCK.parent.mkdir(parents=True, exist_ok=True)
    lockf = open(GPU_LOCK, "w")
    server = None
    try:
        if not oracle_only:
            fcntl.flock(lockf, fcntl.LOCK_EX)
            server = sp.Popen(
                [str(gpu_bin), "--server"],
                text=True,
                stdin=sp.PIPE,
                stdout=sp.PIPE,
                stderr=sp.PIPE,
            )
        for name, src_path in cases:
            raw = src_path.read_bytes()
            entry = detect_entry(raw.decode("utf-8", errors="replace"))
            with tempfile.TemporaryDirectory(dir=BUILD) as work:
                folder = Path(work)
                files = package_dir(folder, {src_path.name: raw})
                c_dev = run_cmd(
                    [str(CPU), "--db", "db_dev", "build", "--dev", entry, "-o", "cpu_dev"],
                    folder,
                )
                if c_dev.returncode != 0:
                    err = c_dev.stderr.decode(errors="replace").strip().splitlines()
                    print(f"ORACLE_FAIL {name}: {err[:3]}")
                    results.append(dict(name=name, oracle_dev=False, gpu_ok=False, err=err[:3]))
                    continue

                obs_dev = run_cmd([str(folder / "cpu_dev")], folder)
                row = dict(
                    name=name,
                    oracle_dev=True,
                    rc=obs_dev.returncode,
                    trap=trap_cat(obs_dev.stderr),
                    stdout=obs_dev.stdout.decode("utf-8", errors="replace")[:80],
                )

                if check_llvm:
                    c_rel = run_cmd(
                        [str(CPU), "--db", "db_rel", "build", "--release", entry, "-o", "cpu_rel"],
                        folder,
                    )
                    row["oracle_release"] = c_rel.returncode == 0
                    if c_rel.returncode == 0:
                        obs_rel = run_cmd([str(folder / "cpu_rel")], folder)
                        row["release_match"] = (
                            obs_rel.returncode == obs_dev.returncode
                            and obs_rel.stdout == obs_dev.stdout
                            and trap_cat(obs_rel.stderr) == trap_cat(obs_dev.stderr)
                        )

                if oracle_only:
                    print(f"ORACLE_OK {name}: rc={row['rc']} trap={row['trap']!r} out={row['stdout']!r}")
                    results.append(row)
                    continue

                assert server is not None and server.stdin and server.stdout
                server.stdin.write("\t".join(map(str, [folder / "gpu", *files])) + "\n")
                server.stdin.flush()
                g_build = int(server.stdout.readline().strip())
                if g_build != 0 or not (folder / "gpu").exists():
                    row["gpu_ok"] = False
                    row["gpu_status"] = f"compile_rc={g_build}"
                    print(f"GPU_TODO  {name}: oracle rc={row['rc']} | gpu {row['gpu_status']}")
                    results.append(row)
                    continue

                obs_gpu = run_cmd([str(folder / "gpu")], folder)
                same = (
                    obs_gpu.returncode == obs_dev.returncode
                    and obs_gpu.stdout == obs_dev.stdout
                    and (
                        trap_cat(obs_gpu.stderr) == trap_cat(obs_dev.stderr)
                        if obs_dev.returncode == 101
                        else obs_gpu.stderr == obs_dev.stderr
                    )
                )
                row["gpu_ok"] = same
                row["gpu_status"] = "PASS" if same else (
                    f"MISMATCH rc={obs_gpu.returncode} vs {obs_dev.returncode} "
                    f"out={obs_gpu.stdout[:40]!r} vs {obs_dev.stdout[:40]!r}"
                )
                tag = "PASS     " if same else "MISMATCH "
                print(f"{tag} {name}: rc={row['rc']} out={row['stdout']!r}")
                results.append(row)
    finally:
        if server is not None:
            server.terminate()
            server.wait(timeout=5)
        lockf.close()

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    (OUT_DIR / "parity_status.json").write_text(json.dumps(results, indent=2) + "\n")
    oracle_ok = sum(1 for r in results if r.get("oracle_dev"))
    gpu_ok = sum(1 for r in results if r.get("gpu_ok"))
    print(f"\nSummary: oracle={oracle_ok}/{len(results)}, gpu_diff_pass={gpu_ok}/{len(results)}")
    return 0 if oracle_ok == len(results) else 1


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--audit", action="store_true")
    ap.add_argument("--verify", action="store_true")
    ap.add_argument("--oracle-only", action="store_true")
    ap.add_argument("--llvm", action="store_true")
    ap.add_argument("--tier", type=int, default=None)
    ap.add_argument("--gpu", type=Path, default=DEFAULT_GPU)
    args = ap.parse_args()
    if args.audit:
        run_audit(args.gpu)
    if args.verify:
        return run_verify(args.gpu, args.tier, args.llvm, args.oracle_only)
    if not args.audit and not args.verify:
        ap.print_help()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
