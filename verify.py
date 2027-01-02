"""Differential verifier and benchmark entry point for blood-gpu vs upstream Blood."""
import argparse
import contextlib
import fcntl
import functools
import json
import os
from pathlib import Path
import re
import select
import statistics
import subprocess as sp
import sys
import tempfile
import time

_ORIG_CWD = Path.cwd()
ROOT = Path(__file__).resolve().parent
os.chdir(ROOT)


def resolve_cli_path(p: Path | None) -> Path | None:
    if p is None:
        return None
    return p if p.is_absolute() else (_ORIG_CWD / p).resolve()


def _find_shared_root() -> Path:
    if (ROOT / ".local" / "blood").exists():
        return ROOT
    p = sp.run(["git", "rev-parse", "--git-common-dir"], capture_output=True, text=True)
    if p.returncode == 0 and p.stdout.strip():
        common = Path(p.stdout.strip())
        if not common.is_absolute():
            common = (ROOT / common).resolve()
        if (common.parent / ".local" / "blood").exists():
            return common.parent
    return ROOT


SHARED_ROOT = _find_shared_root()
BUILD = ROOT / "build"
BUILD.mkdir(parents=True, exist_ok=True)
DEFAULT_GPU = BUILD / "blood-gpu" if (BUILD / "blood-gpu").exists() else SHARED_ROOT / "build" / "blood-gpu"
CPU = SHARED_ROOT / ".local/blood"
GPU_LOCK = SHARED_ROOT / ".local/gpu.lock"


def library() -> Path:
    """Blood's standard library, for --std. A new worktree has no ref/, so the main checkout's is used there.

    Without it the suites would test nothing, so they stop."""
    for root in (ROOT, SHARED_ROOT):
        if (root / "ref/blood/std/vec.blood").is_file():
            return root / "ref/blood/std"
    sys.exit(f"{SHARED_ROOT}/ref/blood/std is missing, so nothing that needs the standard library can be tested")


for _name, _folder in dict(
    TMPDIR="tmp",
    BLOOD_CACHE_DIR="cache/blood",
    XDG_CACHE_HOME="cache",
    CUDA_CACHE_PATH="cuda",
).items():
    os.environ[_name] = str(SHARED_ROOT / ".local" / _folder)

TRAP_RE = re.compile(rb"blood trap:\s*([a-z0-9_]+)")


@contextlib.contextmanager
def gpu_lock(enabled: bool = False):
    """Optionally serialize GPU access via .local/gpu.lock (skipped if already held)."""
    if not enabled or os.environ.get("BLOOD_GPU_LOCKED") == "1" or os.environ.get("BLOOD_GPU_LOCK_HELD") == "1":
        yield
        return
    GPU_LOCK.parent.mkdir(parents=True, exist_ok=True)
    with open(GPU_LOCK, "a+") as lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
        prev_locked = os.environ.get("BLOOD_GPU_LOCKED")
        prev_held = os.environ.get("BLOOD_GPU_LOCK_HELD")
        os.environ["BLOOD_GPU_LOCKED"] = "1"
        os.environ["BLOOD_GPU_LOCK_HELD"] = "1"
        try:
            yield
        finally:
            if prev_locked is None:
                os.environ.pop("BLOOD_GPU_LOCKED", None)
            else:
                os.environ["BLOOD_GPU_LOCKED"] = prev_locked
            if prev_held is None:
                os.environ.pop("BLOOD_GPU_LOCK_HELD", None)
            else:
                os.environ["BLOOD_GPU_LOCK_HELD"] = prev_held
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)


def _drain_stderr(proc) -> str:
    """Read any pending stderr bytes from a live server process without blocking."""
    if proc.stderr is None:
        return ""
    fd = proc.stderr.fileno()
    chunks = []
    # Short initial poll catches stderr flushed just before stdout newline.
    timeout = 0.005
    while True:
        ready, _, _ = select.select([fd], [], [], timeout)
        if not ready:
            break
        data = os.read(fd, 4096)
        if not data:
            break
        chunks.append(data)
        timeout = 0.0
    return b"".join(chunks).decode(errors="replace").strip()


@functools.cache
def c_services() -> re.Pattern:
    """The services of C functions that the standard library declares, such as std.os.Libc."""
    names = set()
    for file in library().rglob("*.blood"):
        names.update(re.findall(r"^pub (?:shareable )?extern service (std\.[\w.#]+)", file.read_text(), re.M))
    return re.compile(r"\b(?:" + "|".join(r"\s*\.\s*".join(map(re.escape, n.split("."))) for n in sorted(names)) + r")\b")


def package(folder: Path, sources: dict[str, bytes]) -> list[Path]:
    # Blood requires a cache outside its checkout. Bound the checkout here.
    sp.run(["git", "init", "-q", folder], check=True)
    # Blood wants the C functions of an extern service listed in the package.
    text = b"\n".join(sources.values()).decode(errors="replace")
    names = sorted(set(re.findall(r'\bfn \w+\([^\n{"]*(?:\{[^}\n]*\} *)?= *"(\w+)"', text))) if "extern service" in text else []
    names += sorted(set(re.findall(r'@c_symbol\("(\w+)"\)', text)) - set(names))
    names += ["@indirect"] if "@indirect" in text else []
    # Those that only std declares and the program asks for, as `// symbols: write`.
    names += [n for line in re.findall(r"^// symbols: (.+)$", text, re.M) for n in line.split() if n not in names]
    ffi = f", ffi: Ffi {{ symbols: {json.dumps(names)} }}" if names else ""
    # Those of the library need no list, but the package has to allow C functions. That says nothing about the code.
    if not names and c_services().search(text):
        ffi = ", ffi: Ffi {}"
    (folder / "package.blood").write_text(f'Package {{ name: "demo"{ffi} }}\n')
    files = []
    for name, data in sources.items():
        file = folder / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(data)
        files.append(file)
    return files


def run(args, folder, check=True):
    return sp.run(args, cwd=folder, capture_output=True, timeout=120, check=check)


def oracle(entry="main", db="store", mode="dev"):
    cmd = [str(CPU), "--db", db, "build"]
    if mode == "dev":
        cmd.append("--dev")
    elif mode == "release":
        cmd.append("--release")
    cmd.extend([entry, "-o", f"cpu_{mode}"])
    return cmd


def resident_detail(server, files: list[Path]) -> tuple[int, str]:
    """Send a compile request to blood-gpu --server and return (rc, stderr_text)."""
    server.stdin.write("\t".join(map(str, [files[0].parent / "gpu", *files])) + "\n")
    server.stdin.flush()
    line = server.stdout.readline()
    if not line:
        err = _drain_stderr(server)
        raise RuntimeError(f"blood-gpu --server exited unexpectedly (stderr={err!r})")
    rc = int(line.strip())
    err = _drain_stderr(server)
    return rc, err


def resident_quick(server, files: list[Path]) -> int:
    """The same without the wait for error text, which takes 5 ms: for timing."""
    server.stdin.write("\t".join(map(str, [files[0].parent / "gpu", *files])) + "\n")
    server.stdin.flush()
    return int(server.stdout.readline())


def resident(server, files: list[Path]) -> int:
    rc, _ = resident_detail(server, files)
    return rc


def trap_category(stderr: bytes) -> str:
    m = TRAP_RE.search(stderr)
    return m.group(1).decode() if m else ""


def observe(exe: Path, space=0):
    """space: limits the address space to so many bytes."""
    try:
        p = sp.run([*(["prlimit", f"--as={space}"] if space else []), str(exe)], cwd=exe.parent, capture_output=True, timeout=10)
    except sp.TimeoutExpired:
        raise AssertionError(f"{exe.name} still running after 10 s") from None
    assert p.returncode >= 0, (exe, p.returncode)
    return p.returncode, p.stdout, p.stderr


def compare(folder: Path, cpu_name="cpu_dev"):
    c_rc, c_out, c_err = observe(folder / cpu_name)
    g_rc, g_out, g_err = observe(folder / "gpu")
    assert c_rc == g_rc and c_out == g_out, (
        (c_rc, c_out, c_err[:120]),
        (g_rc, g_out, g_err[:120]),
    )
    if c_rc == 101:
        c_cat, g_cat = trap_category(c_err), trap_category(g_err)
        assert c_cat and c_cat == g_cat, (
            f"trap category mismatch: cpu={c_cat!r} ({c_err[:120]!r}) vs gpu={g_cat!r} ({g_err[:120]!r})"
        )
        return c_rc, c_out, c_cat
    assert c_err == g_err, f"stderr mismatch: cpu={c_err!r} vs gpu={g_err!r}"
    return c_rc, c_out, ""


def gaps():
    """Programs that Blood and blood-gpu still judge differently. The first line says why.

    gaps/reject: Blood rejects, blood-gpu accepts. gaps/accept: the other way round.
    gaps/run: both accept, but the programs behave differently.
    """
    for kind in ("reject", "accept", "run"):
        for f in sorted(Path("tests/gaps", kind).glob("*.blood")):
            yield f"gap/{kind}/{f.stem}", [f], "main", kind != "reject"


def cases():
    lang_dir = Path("tests/language")
    if lang_dir.is_dir():
        for f in sorted(lang_dir.glob("*.blood")):
            yield "language/" + f.stem, [f], "main", True
        lang_rej = lang_dir / "reject"
        if lang_rej.is_dir():
            for f in sorted(lang_rej.glob("*.blood")):
                yield "language/reject/" + f.stem, [f], "main", False
    for f in sorted(Path("tests").glob("*.blood")):
        yield f.stem, [f], "main", True
    multi_dir = Path("tests/multi")
    if multi_dir.is_dir():
        yield "multi", sorted(multi_dir.glob("*.blood")), "main", True
        for d in sorted(x for x in multi_dir.iterdir() if x.is_dir()):
            yield f"multi/{d.name}", sorted(d.glob("*.blood")), "main", True
    upstream_hello = SHARED_ROOT / "ref/blood/skills/blood/examples/hello.blood"
    if upstream_hello.exists():
        yield "upstream", [upstream_hello], "hello.main", True
    rej_dir = Path("tests/reject")
    if rej_dir.is_dir():
        for f in sorted(rej_dir.glob("*.blood")):
            yield "reject/" + f.stem, [f], "main", False
    corpus = Path("tests/corpus")
    if corpus.is_dir():
        for f in sorted(corpus.glob("*.blood")):
            yield "corpus/" + f.stem, [f], "main", True
        mc = corpus / "multi_compiler"
        if mc.is_dir():
            yield "corpus/multi_compiler", sorted(mc.glob("*.blood")), "main", True
        traps_dir = corpus / "traps"
        if traps_dir.is_dir():
            for f in sorted(traps_dir.glob("*.blood")):
                yield "corpus/traps/" + f.stem, [f], "main", True
        crej_dir = corpus / "reject"
        if crej_dir.is_dir():
            for f in sorted(crej_dir.glob("*.blood")):
                yield "corpus/reject/" + f.stem, [f], "main", False


def server_process(gpu_bin: Path = DEFAULT_GPU):
    return sp.Popen(
        [str(gpu_bin), "--server"],
        text=True,
        stdin=sp.PIPE,
        stdout=sp.PIPE,
        stderr=sp.PIPE,
    )


def _tool_meta(gpu_bin: Path) -> dict:
    git_rev = sp.run(["git", "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()
    oracle_ver = sp.run([str(CPU), "--version"], capture_output=True, text=True).stdout.strip()
    return dict(git_rev=git_rev, gpu_bin=str(gpu_bin), oracle_version=oracle_ver)


def verify(server, filt=None, check_llvm=False, json_out=None, gpu_bin: Path = DEFAULT_GPU):
    bad = []
    results = []
    open_gaps = []
    t_all = time.perf_counter()
    for name, sources, entry, valid in [*cases(), *gaps()]:
        if filt and filt not in name:
            continue
        t0 = time.perf_counter()
        with tempfile.TemporaryDirectory(dir=BUILD) as work:
            folder = Path(work)
            files = package(folder, {f.name: f.read_bytes() for f in sources})
            cpu = run(oracle(entry, db="store_dev", mode="dev"), folder, False)
            gpu, gpu_err = resident_detail(server, files)
            dt_ms = round((time.perf_counter() - t0) * 1000.0, 2)
            if name.startswith("gap/"):
                # A closed gap fails too, so that it moves to the regular cases.
                if (cpu.returncode == 0) != valid:
                    print(f"FAIL {name}: Blood does not behave as recorded, cpu={cpu.returncode}", flush=True)
                    bad.append(name)
                elif name.startswith("gap/run/"):
                    same = gpu == 0 and observe(folder / "cpu_dev") == observe(folder / "gpu")
                    if gpu or same:
                        print(f"FAIL {name}: gap closed or refused (gpu={gpu}); move it to the regular cases", flush=True)
                        bad.append(name)
                    else:
                        print(f"{name} KNOWN GAP: behaves differently", flush=True)
                        open_gaps.append(name)
                elif gpu not in (0, 1) or (gpu == 0) == valid:
                    print(f"FAIL {name}: gap closed or crashed (gpu={gpu}); move it to the regular cases", flush=True)
                    bad.append(name)
                else:
                    print(f"{name} KNOWN GAP: {'accepted' if gpu == 0 else gpu_err}", flush=True)
                    open_gaps.append(name)
                continue
            if not valid:
                llvm_rc = None
                if check_llvm:
                    llvm = run(oracle(entry, db="store_llvm", mode="release"), folder, False)
                    llvm_rc = llvm.returncode
                # Require clean compiler diagnostic (rc == 1), non-empty stderr, and no output binary.
                ok = (
                    cpu.returncode != 0
                    and (llvm_rc is None or llvm_rc != 0)
                    and gpu == 1
                    and bool(gpu_err)
                    and not (folder / "gpu").exists()
                )
                if not ok:
                    print(
                        f"FAIL {name}: cpu_dev={cpu.returncode} cpu_rel={llvm_rc} "
                        f"gpu={gpu} gpu_err={gpu_err!r} exists={(folder / 'gpu').exists()}",
                        flush=True,
                    )
                    bad.append(name)
                    results.append(dict(
                        name=name,
                        kind="reject",
                        ok=False,
                        cpu_rc=cpu.returncode,
                        cpu_release_rc=llvm_rc,
                        gpu_rc=gpu,
                        gpu_err=gpu_err[:240],
                        duration_ms=dt_ms,
                    ))
                    continue
                print(f"{name} both rejected ({gpu_err})", flush=True)
                results.append(dict(
                    name=name,
                    kind="reject",
                    ok=True,
                    cpu_rc=cpu.returncode,
                    cpu_release_rc=llvm_rc,
                    gpu_rc=gpu,
                    gpu_err=gpu_err[:240],
                    duration_ms=dt_ms,
                ))
                continue

            if cpu.returncode or gpu:
                cpu_err = cpu.stderr.decode(errors="replace").strip()
                print(
                    f"FAIL {name}: build failed cpu={cpu.returncode} gpu={gpu} "
                    f"gpu_err={gpu_err!r} cpu_err={cpu_err[:160]!r}",
                    flush=True,
                )
                bad.append(name)
                results.append(dict(
                    name=name,
                    kind="positive",
                    ok=False,
                    cpu_rc=cpu.returncode,
                    gpu_rc=gpu,
                    gpu_err=gpu_err[:240],
                    cpu_err=cpu_err[:240],
                    duration_ms=dt_ms,
                ))
                continue

            try:
                rc, out, trap = compare(folder, "cpu_dev")
                release_ok = None
                if check_llvm:
                    llvm = run(oracle(entry, db="store_llvm", mode="release"), folder, False)
                    assert llvm.returncode == 0, llvm.stderr.decode(errors="replace")
                    compare(folder, "cpu_release")
                    release_ok = True
            except AssertionError as ex:
                print(f"FAIL {name}: {ex}", flush=True)
                bad.append(name)
                results.append(dict(
                    name=name,
                    kind="positive",
                    ok=False,
                    error=str(ex)[:320],
                    duration_ms=dt_ms,
                ))
                continue

            dt_ms = round((time.perf_counter() - t0) * 1000.0, 2)
            label = (rc, out, f"trap:{trap}") if trap else (rc, out)
            print(name, label, flush=True)
            results.append(dict(
                name=name,
                kind="trap" if trap else "positive",
                ok=True,
                rc=rc,
                trap=trap,
                stdout_bytes=len(out),
                release_ok=release_ok,
                duration_ms=dt_ms,
            ))

    passed = sum(1 for r in results if r["ok"])
    pos_passed = sum(1 for r in results if r["ok"] and r["kind"] == "positive")
    trap_passed = sum(1 for r in results if r["ok"] and r["kind"] == "trap")
    rej_passed = sum(1 for r in results if r["ok"] and r["kind"] == "reject")
    total_ms = round((time.perf_counter() - t_all) * 1000.0, 1)
    mode_tag = "dev+release" if check_llvm else "dev"
    print(
        f"\nVerified {passed}/{len(results)} cases ({len(bad)} failed) "
        f"[mode={mode_tag}, pos={pos_passed}, trap={trap_passed}, reject={rej_passed}, "
        f"known gaps={len(open_gaps)}, {total_ms:.0f} ms]",
        flush=True,
    )
    if json_out:
        meta = _tool_meta(gpu_bin)
        report = dict(
            **meta,
            oracle_mode=mode_tag,
            check_llvm=check_llvm,
            passed=passed,
            failed_count=len(bad),
            total=len(results),
            positive_passed=pos_passed,
            trap_passed=trap_passed,
            reject_passed=rej_passed,
            duration_ms=total_ms,
            failed=bad,
            known_gaps=open_gaps,
            cases=results,
        )
        Path(json_out).parent.mkdir(parents=True, exist_ok=True)
        Path(json_out).write_text(json.dumps(report, indent=2) + "\n")
    assert not bad, bad


def tree(depth, count):
    # Every function is reachable. Distinct leaves discourage deduplication.
    parts = [""] * count
    parts[0] = "pub fn main() -> u8 { (f1(7) % 251).to_u8() }\n"
    for i in range(1, 2**depth):
        body = f"x + {i}" if i >= 2**(depth - 1) else f"f{2*i}(x) + f{2*i+1}(x)"
        parts[i % count] += f"fn f{i}(x: u64) -> u64 {{ {body} }}\n"
    return {f"unit{i}.blood": part.encode() for i, part in enumerate(parts)}


def measured(fn, times):
    result = []
    for i in range(times):
        start = time.perf_counter_ns()
        fn(i)
        result.append(round((time.perf_counter_ns() - start) / 1e6, 3))
    return result


def benchmark(gpu_bin: Path = DEFAULT_GPU):
    records = []
    for depth, count in [(1, 1), (7, 1), (10, 1), (10, 16), (12, 32)]:
        with tempfile.TemporaryDirectory(dir=BUILD) as work:
            folder = Path(work)
            files = package(folder, tree(depth, count))

            def warm(_):
                if resident_quick(server, files) != 0:
                    raise RuntimeError("resident compile failed")

            row = dict(
                functions=2**depth,
                files=count,
                bytes=sum(f.stat().st_size for f in files),
                lines=sum(f.read_bytes().count(b"\n") for f in files),
            )
            row["cpu_fresh"] = measured(lambda i: run(oracle(db=f"db{i}", mode="dev"), folder), 3)
            row["cpu_repeat"] = measured(lambda i: run(oracle(db="db2", mode="dev"), folder), 5)
            row["cold"] = measured(lambda i: run([str(gpu_bin), "gpu", *map(str, files)], folder), 3)
            row["result"] = compare(folder, "cpu_dev")[0]
            leaves = 2**(depth - 1)
            assert row["result"] == sum(7 + j for j in range(leaves, 2 * leaves)) % 251
            with server_process(gpu_bin) as server:
                warm(0)
                row["resident"] = measured(warm, 15)
            compare(folder, "cpu_dev")
            records.append(row)
            print({k: statistics.median(v) if isinstance(v, list) else v for k, v in row.items()}, flush=True)
            (BUILD / "times.json").write_text(json.dumps(records, indent=2) + "\n")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run the verifier without Python optimization")
    ap = argparse.ArgumentParser(description="Differential verifier for blood-gpu")
    ap.add_argument("--bench", action="store_true", help="Run scaling benchmarks")
    ap.add_argument("--gpu", type=Path, default=DEFAULT_GPU, help="Path to blood-gpu binary")
    ap.add_argument("--filter", type=str, default=None, help="Only run cases containing substring")
    ap.add_argument(
        "--llvm",
        "--release",
        dest="llvm",
        action="store_true",
        help="Also verify against LLVM --release oracle (both positive and reject cases)",
    )
    ap.add_argument("--lock", action="store_true", help="Serialize GPU access using .local/gpu.lock")
    ap.add_argument("--json", type=Path, default=None, help="Write JSON verification report")
    args = ap.parse_args()
    args.gpu = resolve_cli_path(args.gpu)
    args.json = resolve_cli_path(args.json)
    try:
        with gpu_lock(args.lock):
            if args.bench:
                benchmark(args.gpu)
            else:
                with server_process(args.gpu) as server:
                    verify(server, filt=args.filter, check_llvm=args.llvm, json_out=args.json, gpu_bin=args.gpu)
    except sp.CalledProcessError as ex:
        print(ex.stderr.decode(errors="replace"))
        raise
