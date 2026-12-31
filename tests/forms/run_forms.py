"""Oracle-verified differential fixture runner & frontend parity matrix for tests/forms/."""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import os
from pathlib import Path
import re
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FORMS = Path(__file__).resolve().parent
BUILD = ROOT / "build"
DEFAULT_GPU = BUILD / "blood-gpu"
CPU = ROOT / ".local/blood"

for _name, _folder in dict(
    TMPDIR="tmp",
    BLOOD_CACHE_DIR="cache/blood",
    XDG_CACHE_HOME="cache",
    CUDA_CACHE_PATH="cuda",
).items():
    os.environ[_name] = str(ROOT / ".local" / _folder)

ENTRY_RE = re.compile(r"//\s*ENTRY:\s*([A-Za-z0-9_.]+)")
CODE_RE = re.compile(r"//\s*EXPECT_CODE:\s*([A-Za-z0-9_]+)")
CAT_RE = re.compile(r"//\s*CATEGORY:\s*([A-Za-z0-9_/-]+)")
TRAP_RE = re.compile(r"blood trap:\s*([a-z0-9_]+)")


def trap_cat(stderr: str) -> str:
    m = TRAP_RE.search(stderr)
    return m.group(1) if m else ""


def parse_meta(sources: list[Path]):
    entry = "main"
    expect_code = None
    category = None
    for f in sources:
        text = f.read_text(errors="replace")
        for line in text.splitlines()[:10]:
            if not line.startswith("//"):
                break
            if m := ENTRY_RE.search(line):
                entry = m.group(1)
            if m := CODE_RE.search(line):
                expect_code = m.group(1)
            if m := CAT_RE.search(line):
                category = m.group(1)
    if not category:
        stem = sources[0].parent.name if len(sources) > 1 else sources[0].stem
        category = stem.split("_")[0]
    return entry, expect_code, category


def package(folder: Path, sources: list[Path]) -> list[Path]:
    sp.run(["git", "init", "-q", folder], check=True)
    (folder / "package.blood").write_text('Package { name: "forms" }\n')
    files = []
    for src in sources:
        dst = folder / src.name
        dst.write_bytes(src.read_bytes())
        files.append(dst)
    return files


def discover_cases():
    out = []
    for f in sorted(FORMS.glob("*.blood")):
        entry, code, cat = parse_meta([f])
        out.append((f"forms/{f.stem}", [f], entry, True, code, cat))
    rej = FORMS / "reject"
    if rej.is_dir():
        for f in sorted(rej.glob("*.blood")):
            entry, code, cat = parse_meta([f])
            out.append((f"forms/reject/{f.stem}", [f], entry, False, code, cat))
    multi = FORMS / "multi"
    if multi.is_dir():
        for d in sorted(p for p in multi.iterdir() if p.is_dir()):
            srcs = sorted(d.glob("*.blood"))
            if srcs:
                entry, code, cat = parse_meta(srcs)
                out.append((f"forms/multi/{d.name}", srcs, entry, True, code, cat))
    mrej = FORMS / "multi_reject"
    if mrej.is_dir():
        for d in sorted(p for p in mrej.iterdir() if p.is_dir()):
            srcs = sorted(d.glob("*.blood"))
            if srcs:
                entry, code, cat = parse_meta(srcs)
                out.append((f"forms/multi_reject/{d.name}", srcs, entry, False, code, cat))
    return out


def run_cmd(args, cwd):
    return sp.run(args, cwd=cwd, capture_output=True, timeout=60, check=False)


def check_oracle_case(case):
    name, sources, entry, valid, expect_code, cat = case
    BUILD.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as work:
        folder = Path(work)
        package(folder, sources)
        chk = run_cmd([str(CPU), "--json", "--db", "store", "check"], folder)
        diag_codes = []
        diags = []
        try:
            payload = json.loads(chk.stdout.decode(errors="replace"))
            for d in payload.get("diagnostics", []):
                if isinstance(d, str):
                    diags.append(d.splitlines()[0])
                    if m := re.search(r"rejected\s+([a-z0-9_]+):", d):
                        diag_codes.append(m.group(1))
                elif isinstance(d, dict) and d.get("code"):
                    diag_codes.append(d["code"])
                    diags.append(f"{d.get('code')}: {d.get('message', '')}")
        except Exception:
            pass

        if not valid:
            # Also check build if check succeeded (e.g. build-only checks)
            if chk.returncode == 0:
                bld = run_cmd([str(CPU), "--db", "store", "build", "--dev", entry, "-o", "cpu_dev"], folder)
                if bld.returncode == 0:
                    return dict(name=name, cat=cat, valid=valid, oracle_ok=False,
                                reason="oracle unexpectedly accepted reject fixture", codes=diag_codes)
            if expect_code and expect_code not in diag_codes:
                return dict(name=name, cat=cat, valid=valid, oracle_ok=False,
                            reason=f"expected code {expect_code!r}, got {diag_codes!r} ({diags[:1]})", codes=diag_codes)
            return dict(name=name, cat=cat, valid=valid, oracle_ok=True, codes=diag_codes)

        if chk.returncode != 0:
            err = "; ".join(diags[:2]) if diags else (chk.stdout + chk.stderr).decode(errors="replace").strip()[:300]
            return dict(name=name, cat=cat, valid=valid, oracle_ok=False,
                        reason=f"oracle check failed: {err}", codes=diag_codes)
        bld = run_cmd([str(CPU), "--db", "store", "build", "--dev", entry, "-o", "cpu_dev"], folder)
        if bld.returncode != 0:
            err = (bld.stdout + bld.stderr).decode(errors="replace").strip()[:300]
            return dict(name=name, cat=cat, valid=valid, oracle_ok=False,
                        reason=f"oracle build failed: {err}", codes=diag_codes)
        exe = run_cmd([str(folder / "cpu_dev")], folder)
        return dict(name=name, cat=cat, valid=valid, oracle_ok=True,
                    rc=exe.returncode, stdout=exe.stdout.decode(errors="replace"),
                    stderr=exe.stderr.decode(errors="replace"))


def run_gpu_differential(cases, gpu_bin: Path, oracle_results: dict):
    results = []
    with sp.Popen([str(gpu_bin), "--server"], text=True, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE) as server:
        for name, sources, entry, valid, expect_code, cat in cases:
            with tempfile.TemporaryDirectory(dir=BUILD) as work:
                folder = Path(work)
                files = package(folder, sources)
                target = "--check" if not valid and cat == "test_body" else folder / "gpu"
                server.stdin.write("\t".join(map(str, [target, *files])) + "\n")
                server.stdin.flush()
                gpu_rc = int(server.stdout.readline().strip())
                if not valid:
                    gpu_ok = gpu_rc == 1 and not (folder / "gpu").exists()
                    results.append(dict(name=name, cat=cat, valid=valid, gpu_ok=gpu_ok, gpu_rc=gpu_rc))
                else:
                    if gpu_rc != 0:
                        results.append(dict(name=name, cat=cat, valid=valid, gpu_ok=False, gpu_rc=gpu_rc))
                    else:
                        g = run_cmd([str(folder / "gpu")], folder)
                        orc = oracle_results.get(name)
                        if orc and orc.get("oracle_ok"):
                            g_out = g.stdout.decode(errors="replace")
                            g_err = g.stderr.decode(errors="replace")
                            if orc["rc"] == 101:
                                c_cat, g_cat = trap_cat(orc["stderr"]), trap_cat(g_err)
                                ok = (g.returncode == 101 and g_out == orc["stdout"] and bool(c_cat) and c_cat == g_cat)
                            else:
                                ok = (g.returncode == orc["rc"] and g_out == orc["stdout"] and g_err == orc["stderr"])
                            results.append(dict(name=name, cat=cat, valid=valid, gpu_ok=ok,
                                                cpu_rc=orc["rc"], gpu_run_rc=g.returncode))
                        else:
                            results.append(dict(name=name, cat=cat, valid=valid, gpu_ok=(g.returncode >= 0),
                                                gpu_run_rc=g.returncode))
    return results


def main():
    ap = argparse.ArgumentParser(description="Frontend forms oracle verifier & parity matrix")
    ap.add_argument("--oracle-only", action="store_true", help="Only validate fixtures against .local/blood")
    ap.add_argument("--skip-oracle", action="store_true", help="Skip CPU oracle (use --oracle-cache if present)")
    ap.add_argument("--oracle-cache", type=Path, default=None, help="Read/write oracle results JSON cache")
    ap.add_argument("--gpu", type=Path, default=None, help="Run differential check against blood-gpu binary")
    ap.add_argument("--filter", type=str, default=None, help="Substring filter on case name")
    ap.add_argument("--jobs", type=int, default=8, help="Parallel oracle workers")
    ap.add_argument("--json", type=Path, default=None, help="Write JSON report")
    args = ap.parse_args()

    cases = [c for c in discover_cases() if not args.filter or args.filter in c[0]]
    if not cases:
        print("No fixtures found.")
        return 0

    oracle_results = {}
    bad_oracle = []
    if args.skip_oracle:
        if args.oracle_cache and args.oracle_cache.exists():
            cached = json.loads(args.oracle_cache.read_text())
            oracle_results = {r["name"]: r for r in cached}
    else:
        with ThreadPoolExecutor(max_workers=args.jobs) as ex:
            futs = {ex.submit(check_oracle_case, c): c[0] for c in cases}
            for fut in as_completed(futs):
                r = fut.result()
                oracle_results[r["name"]] = r

        for c in cases:
            r = oracle_results[c[0]]
            if not r["oracle_ok"]:
                bad_oracle.append(r)
                print(f"ORACLE FAIL {r['name']}: {r['reason']}")
            else:
                extra = f"rc={r['rc']}" if r["valid"] else f"codes={r.get('codes', [])}"
                print(f"ORACLE OK   {r['name']} ({extra})")

        print(f"\nOracle verified: {len(cases) - len(bad_oracle)}/{len(cases)}")
        if args.oracle_cache:
            args.oracle_cache.parent.mkdir(parents=True, exist_ok=True)
            args.oracle_cache.write_text(json.dumps([oracle_results[c[0]] for c in cases], indent=2) + "\n")

    gpu_results = None
    if args.gpu and not args.oracle_only:
        gpu_results = run_gpu_differential(cases, args.gpu, oracle_results)
        by_cat = {}
        for r in gpu_results:
            st = by_cat.setdefault(r["cat"], [0, 0])
            st[1] += 1
            if r["gpu_ok"]:
                st[0] += 1
        print("\n=== Frontend GPU Parity Matrix (tests/forms) ===")
        for cat, (p, t) in sorted(by_cat.items()):
            print(f"  {cat:<14} {p}/{t}")
        tot_p = sum(1 for r in gpu_results if r["gpu_ok"])
        print(f"  TOTAL          {tot_p}/{len(gpu_results)}")

    if args.json:
        args.json.write_text(json.dumps(dict(
            oracle=[oracle_results[c[0]] for c in cases if c[0] in oracle_results],
            gpu=gpu_results,
        ), indent=2) + "\n")

    return 1 if bad_oracle else 0


if __name__ == "__main__":
    sys.exit(main())
