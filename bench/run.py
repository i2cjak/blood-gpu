"""RTX 5080 (sm_120) benchmark suite for blood-gpu vs upstream Blood (CPU --dev & --release)."""
import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess as sp
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import verify as V  # noqa: E402

BENCH_DIR = Path(__file__).resolve().parent
BUILD = V.BUILD


def generate_tree(depth: int, file_count: int) -> tuple[dict[str, bytes], int]:
    """Synthetic binary call tree: 2^depth functions across file_count files."""
    parts = [""] * file_count
    parts[0] = "pub fn main() -> u8 { (f1(7) % 251).to_u8() }\n"
    for i in range(1, 2**depth):
        body = f"x + {i}" if i >= 2**(depth - 1) else f"f{2*i}(x) + f{2*i+1}(x)"
        parts[i % file_count] += f"fn f{i}(x: u64) -> u64 {{ {body} }}\n"
    leaves = 2**(depth - 1)
    expected = sum(7 + j for j in range(leaves, 2 * leaves)) % 251
    return {f"unit{i}.blood": part.encode() for i, part in enumerate(parts)}, expected


def generate_rich(modules: int, fns_per_mod: int) -> dict[str, bytes]:
    """Rich Blood feature corpus: structs, enums+match, arrays+for, while+break, services/layers, generics."""
    files: dict[str, bytes] = {}
    preamble = """struct Acc { total: u64, count: u64 }
enum Mode { Add, Mix, Clamp }
service Bias { fn offset(x: u64) -> u64; }
layer BiasA: Bias { fn offset(x: u64) -> u64 { x + 3 } }
layer BiasB: Bias { fn offset(x: u64) -> u64 { x * 2 + 1 } }
fn id<T>(move v: T) -> T { v }
fn apply_mode(m: Mode, a: u64, b: u64) -> u64 {
    match m {
        .Add => a + b,
        .Mix => (a * 3 + b) % 997,
        .Clamp => if a > b { a - b } else { b - a },
    }
}
"""
    files["common.blood"] = preamble.encode()
    mod_calls = []
    for m in range(modules):
        lines = []
        fn_names = []
        for k in range(fns_per_mod):
            name = f"m{m}_f{k}"
            fn_names.append(name)
            c1 = (m * 17 + k * 7 + 3) % 97 + 1
            c2 = (m * 13 + k * 5 + 1) % 53 + 1
            mode = ["Mode.Add", "Mode.Mix", "Mode.Clamp"][(m + k) % 3]
            lines.append(
                f"fn {name}(seed: u64) -> u64 needs {{ Bias }} {{\n"
                f"    let xs: [u64; 4] = [seed + {c1}, seed + {c2}, {c1 + c2}, seed % 19]\n"
                f"    let acc = Acc {{ total: 0, count: xs.len }}\n"
                f"    let s: u64 = acc.total\n"
                f"    for i in 0..xs.len {{\n"
                f"        s += apply_mode({mode}, xs[i], Bias.offset(i))\n"
                f"    }}\n"
                f"    let w: u64 = 0\n"
                f"    while w < 3 {{\n"
                f"        s = (s + id<u64>(move w)) % 65521\n"
                f"        w += 1\n"
                f"        if w == 2 {{ break }}\n"
                f"    }}\n"
                f"    (s + acc.count) % 65521\n"
                f"}}\n"
            )
        # Module entry combines all functions in this module
        comb_body = " + ".join(f"{fn}(x + {idx})" for idx, fn in enumerate(fn_names))
        lines.append(f"fn mod_{m}(x: u64) -> u64 needs {{ Bias }} {{ ({comb_body}) % 65521 }}\n")
        files[f"mod_{m:02d}.blood"] = "".join(lines).encode()
        mod_calls.append(f"mod_{m}({m + 1})")

    main_lines = [
        "pub fn main() -> u8 {\n",
        "    let total: u64 = 0\n",
    ]
    for idx, call in enumerate(mod_calls):
        layer = "BiasA" if idx % 2 == 0 else "BiasB"
        main_lines.append(f"    total = (total + provide {{ {layer} }} {{ {call} }}) % 251\n")
    main_lines.append("    total.to_u8()\n}\n")
    files["main.blood"] = "".join(main_lines).encode()
    return files


def generate_large_body(stmts: int) -> tuple[dict[str, bytes], int]:
    """Single monolithic function with `stmts` arithmetic statements to stress intra-function lowering/codegen."""
    lines = ["pub fn main() -> u8 {\n", "    let acc: u64 = 7\n"]
    acc = 7
    for i in range(1, stmts + 1):
        c = (i * 13 + 5) % 97 + 1
        if i % 3 == 0:
            lines.append(f"    acc = (acc * 3 + {c}) % 65521\n")
            acc = (acc * 3 + c) % 65521
        elif i % 3 == 1:
            lines.append(f"    acc = (acc + {c}) % 65521\n")
            acc = (acc + c) % 65521
        else:
            lines.append(f"    acc = (acc + {c} * 2) % 65521\n")
            acc = (acc + c * 2) % 65521
    lines.append("    (acc % 251).to_u8()\n}\n")
    return {"large_body.blood": "".join(lines).encode()}, acc % 251


def detect_profile_support(gpu_bin: Path) -> bool:
    with tempfile.TemporaryDirectory(dir=BUILD) as work:
        p = Path(work) / "t.blood"
        p.write_text("pub fn main() -> u8 { 7 }\n")
        r = sp.run([str(gpu_bin), "--profile", str(Path(work) / "exe"), str(p)], capture_output=True, text=True)
        if r.returncode != 0:
            return False
        for line in r.stderr.splitlines():
            line = line.strip()
            if line.startswith("{") and ("device_ms" in line or "host_ms" in line):
                return True
        return False


def profile_resident(gpu_bin: Path, files: list[Path], runs: int = 15) -> dict | None:
    """Run blood-gpu --profile --server and collect median per-stage host_ms and device_ms."""
    with sp.Popen(
        [str(gpu_bin), "--profile", "--server"],
        text=True,
        stdin=sp.PIPE,
        stdout=sp.PIPE,
        stderr=sp.PIPE,
    ) as proc:
        req = "\t".join(map(str, [files[0].parent / "gpu", *files])) + "\n"
        # Warmup
        proc.stdin.write(req)
        proc.stdin.flush()
        if int(proc.stdout.readline().strip()) != 0:
            return None
        _ = proc.stderr.readline()

        host_samples: dict[str, list[float]] = {}
        dev_samples: dict[str, list[float]] = {}
        for _ in range(runs):
            proc.stdin.write(req)
            proc.stdin.flush()
            if int(proc.stdout.readline().strip()) != 0:
                return None
            line = proc.stderr.readline().strip()
            data = json.loads(line)
            for k, v in data.get("host_ms", {}).items():
                host_samples.setdefault(k, []).append(float(v))
            for k, v in data.get("device_ms", {}).items():
                dev_samples.setdefault(k, []).append(float(v))
        proc.stdin.close()
        proc.wait(timeout=10)

    host_med = {k: round(statistics.median(v), 4) for k, v in host_samples.items()}
    dev_med = {k: round(statistics.median(v), 4) for k, v in dev_samples.items()}
    return {
        "host_ms": host_med,
        "device_ms": dev_med,
        "device_total_ms": round(sum(dev_med.values()), 4),
        "host_total_ms": round(sum(host_med.values()), 4),
    }


def measure_exec(exe: Path, runs: int = 5) -> float:
    times = []
    for _ in range(runs):
        t0 = time.perf_counter_ns()
        r = sp.run([str(exe)], cwd=exe.parent, capture_output=True, timeout=60)
        assert r.returncode >= 0
        times.append((time.perf_counter_ns() - t0) / 1e6)
    return round(statistics.median(times), 3)


def hardware_info() -> dict:
    gpu = sp.run(
        ["nvidia-smi", "--query-gpu=name,compute_cap,memory.total,driver_version", "--format=csv,noheader"],
        capture_output=True,
        text=True,
    ).stdout.strip()
    cpu = ""
    for line in sp.run(["lscpu"], capture_output=True, text=True).stdout.splitlines():
        if "Model name:" in line:
            cpu = line.split(":", 1)[1].strip()
            break
    blood_ver = sp.run([str(V.CPU), "--version"], capture_output=True, text=True).stdout.strip()
    git_rev = sp.run(["git", "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()
    load1, load5, load15 = os.getloadavg()
    return dict(gpu=gpu, cpu=cpu, blood=blood_ver, git_rev=git_rev, loadavg=f"{load1:.2f}, {load5:.2f}, {load15:.2f}")


def benchmark_workload(
    name: str,
    kind: str,
    sources: dict[str, bytes],
    fn_count: int,
    gpu_bin: Path,
    has_profile: bool,
    run_llvm: bool,
    expected_rc: int | None = None,
    interleaved: bool = False,
    rounds: int = 5,
    quiet_threshold: float = 4.0,
    gpu_only: bool = False,
) -> dict | None:
    with tempfile.TemporaryDirectory(dir=BUILD) as work:
        folder = Path(work)
        files = V.package(folder, sources)
        total_bytes = sum(f.stat().st_size for f in files)
        total_lines = sum(f.read_bytes().count(b"\n") for f in files)

        # Quick check that GPU compiles this workload
        probe = sp.run([str(gpu_bin), "gpu", *map(str, files)], cwd=folder, capture_output=True, text=True)
        if probe.returncode != 0:
            print(f"SKIP {name}: gpu compile failed ({probe.stderr.strip()})", flush=True)
            return None

        load_samples: list[float] = []

        def sample_load():
            load_samples.append(round(os.getloadavg()[0], 2))

        if gpu_only:
            sample_load()
            gpu_cold = V.measured(lambda i: V.run([str(gpu_bin), "gpu", *map(str, files)], folder), 3)
            with V.server_process(gpu_bin) as server:
                assert V.resident(server, files) == 0
                gpu_resident = V.measured(lambda _: _assert_zero(V.resident_quick(server, files)), 15)
            sample_load()
            prof = profile_resident(gpu_bin, files, runs=15) if has_profile else None
            rc, _, _ = V.observe(folder / "gpu")
            if expected_rc is not None:
                assert rc == expected_rc, (name, rc, expected_rc)
            res_med = statistics.median(gpu_resident)
            res_min = min(gpu_resident)
            gpu_elf_bytes = (folder / "gpu").stat().st_size
            gpu_exec_ms = measure_exec(folder / "gpu", runs=3)
            row = {
                "name": name,
                "kind": kind,
                "files": len(files),
                "functions": fn_count,
                "lines": total_lines,
                "bytes": total_bytes,
                "result_rc": rc,
                "load1_min": min(load_samples),
                "load1_max": max(load_samples),
                "quiet": max(load_samples) < quiet_threshold,
                "interleaved": False,
                "gpu_only": True,
                "cpu_dev_fresh_ms": None,
                "cpu_dev_fresh_min_ms": None,
                "cpu_dev_repeat_ms": None,
                "cpu_dev_repeat_min_ms": None,
                "cpu_llvm_fresh_ms": None,
                "gpu_cold_ms": round(statistics.median(gpu_cold), 3),
                "gpu_cold_min_ms": round(min(gpu_cold), 3),
                "gpu_resident_ms": round(res_med, 3),
                "gpu_resident_min_ms": round(res_min, 3),
                "speedup_vs_dev": None,
                "speedup_vs_llvm": None,
                "loc_per_sec": int(total_lines / (res_med / 1000.0)) if res_med > 0 else 0,
                "mb_per_sec": round((total_bytes / (1024 * 1024)) / (res_med / 1000.0), 2) if res_med > 0 else 0.0,
                "gpu_elf_bytes": gpu_elf_bytes,
                "cpu_elf_bytes": None,
                "gpu_exec_ms": gpu_exec_ms,
                "cpu_exec_ms": None,
                "profile": prof,
                "raw": {"gpu_cold": gpu_cold, "gpu_resident": gpu_resident},
            }
            dev_ms = prof["device_total_ms"] if prof else 0.0
            print(
                f"{name:22s} | fns={fn_count:6d} bytes={total_bytes:>9,d} | "
                f"gpu_cold={row['gpu_cold_ms']:6.2f}ms | "
                f"gpu_res={row['gpu_resident_ms']:6.3f}ms (min={res_min:6.3f}ms, dev={dev_ms:6.3f}ms, "
                f"{row['mb_per_sec']:6.1f} MB/s) rc={rc}",
                flush=True,
            )
            return row

        if interleaved:
            cpu_dev_fresh: list[float] = []
            cpu_dev_repeat: list[float] = []
            gpu_cold: list[float] = []
            gpu_resident: list[float] = []
            # Prime CPU warm DB once before interleaved rounds
            V.run(V.oracle(db="db_warm", mode="dev"), folder)
            with V.server_process(gpu_bin) as server:
                assert V.resident(server, files) == 0
                for r_idx in range(rounds):
                    sample_load()
                    gpu_resident.extend(V.measured(lambda _: _assert_zero(V.resident_quick(server, files)), 3))
                    cpu_dev_repeat.extend(V.measured(lambda _: V.run(V.oracle(db="db_warm", mode="dev"), folder), 1))
                    gpu_cold.extend(V.measured(lambda _: V.run([str(gpu_bin), "gpu", *map(str, files)], folder), 1))
                    cpu_dev_fresh.extend(V.measured(lambda _: V.run(V.oracle(db=f"db_dev_{r_idx}", mode="dev"), folder), 1))
                    sample_load()
            cpu_llvm_fresh = None
            if run_llvm:
                cpu_llvm_fresh = V.measured(lambda i: V.run(V.oracle(db=f"db_rel_{i}", mode="release"), folder), 2)
            rc, _, _ = V.compare(folder, "cpu_dev")
            if expected_rc is not None:
                assert rc == expected_rc, (name, rc, expected_rc)
            if run_llvm:
                V.compare(folder, "cpu_release")
        else:
            sample_load()
            fresh_runs = 1 if fn_count >= 16384 else 3
            repeat_runs = 3 if fn_count >= 16384 else 5
            cpu_dev_fresh = V.measured(lambda i: V.run(V.oracle(db=f"db_dev_{i}", mode="dev"), folder), fresh_runs)
            cpu_dev_repeat = V.measured(lambda i: V.run(V.oracle(db=f"db_dev_{fresh_runs - 1}", mode="dev"), folder), repeat_runs)

            cpu_llvm_fresh = None
            if run_llvm:
                cpu_llvm_fresh = V.measured(lambda i: V.run(V.oracle(db=f"db_rel_{i}", mode="release"), folder), 2)

            gpu_cold = V.measured(lambda i: V.run([str(gpu_bin), "gpu", *map(str, files)], folder), 3)
            rc, _, _ = V.compare(folder, "cpu_dev")
            if expected_rc is not None:
                assert rc == expected_rc, (name, rc, expected_rc)
            if run_llvm:
                V.compare(folder, "cpu_release")

            with V.server_process(gpu_bin) as server:
                assert V.resident(server, files) == 0
                gpu_resident = V.measured(lambda _: _assert_zero(V.resident_quick(server, files)), 15)
            V.compare(folder, "cpu_dev")
            sample_load()

        prof = profile_resident(gpu_bin, files, runs=15) if has_profile else None

        res_med = statistics.median(gpu_resident)
        res_min = min(gpu_resident)
        cpu_med = statistics.median(cpu_dev_fresh)
        cpu_min = min(cpu_dev_fresh)
        rep_med = statistics.median(cpu_dev_repeat)
        rep_min = min(cpu_dev_repeat)
        cold_med = statistics.median(gpu_cold)
        cold_min = min(gpu_cold)
        llvm_med = statistics.median(cpu_llvm_fresh) if cpu_llvm_fresh else None
        is_quiet = max(load_samples) < quiet_threshold

        gpu_elf_bytes = (folder / "gpu").stat().st_size
        cpu_elf_bytes = (folder / "cpu_dev").stat().st_size
        gpu_exec_ms = measure_exec(folder / "gpu", runs=5)
        cpu_exec_ms = measure_exec(folder / "cpu_dev", runs=5)

        row = {
            "name": name,
            "kind": kind,
            "files": len(files),
            "functions": fn_count,
            "lines": total_lines,
            "bytes": total_bytes,
            "result_rc": rc,
            "load1_min": min(load_samples),
            "load1_max": max(load_samples),
            "quiet": is_quiet,
            "interleaved": interleaved,
            "gpu_only": False,
            "cpu_dev_fresh_ms": round(cpu_med, 3),
            "cpu_dev_fresh_min_ms": round(cpu_min, 3),
            "cpu_dev_repeat_ms": round(rep_med, 3),
            "cpu_dev_repeat_min_ms": round(rep_min, 3),
            "cpu_llvm_fresh_ms": round(llvm_med, 3) if llvm_med is not None else None,
            "gpu_cold_ms": round(cold_med, 3),
            "gpu_cold_min_ms": round(cold_min, 3),
            "gpu_resident_ms": round(res_med, 3),
            "gpu_resident_min_ms": round(res_min, 3),
            "speedup_vs_dev": round(cpu_med / res_med, 2) if (is_quiet and res_med > 0) else None,
            "speedup_vs_llvm": round(llvm_med / res_med, 2) if (is_quiet and llvm_med and res_med > 0) else None,
            "loc_per_sec": int(total_lines / (res_med / 1000.0)) if res_med > 0 else 0,
            "mb_per_sec": round((total_bytes / (1024 * 1024)) / (res_med / 1000.0), 2) if res_med > 0 else 0.0,
            "gpu_elf_bytes": gpu_elf_bytes,
            "cpu_elf_bytes": cpu_elf_bytes,
            "gpu_exec_ms": gpu_exec_ms,
            "cpu_exec_ms": cpu_exec_ms,
            "profile": prof,
            "raw": {
                "cpu_dev_fresh": cpu_dev_fresh,
                "cpu_dev_repeat": cpu_dev_repeat,
                "cpu_llvm_fresh": cpu_llvm_fresh,
                "gpu_cold": gpu_cold,
                "gpu_resident": gpu_resident,
            },
        }
        ratio_str = f"{row['speedup_vs_dev']:6.1f}x" if row["speedup_vs_dev"] is not None else " noisy"
        print(
            f"{name:22s} | fns={fn_count:5d} loc={total_lines:6d} | "
            f"cpu_dev={row['cpu_dev_fresh_ms']:7.2f}ms | "
            f"gpu_cold={row['gpu_cold_ms']:6.2f}ms | "
            f"gpu_res={row['gpu_resident_ms']:6.3f}ms "
            f"({ratio_str}, {row['loc_per_sec']:>9,d} LOC/s, load1={row['load1_min']:.1f}-{row['load1_max']:.1f})",
            flush=True,
        )
        return row


def _assert_zero(rc: int):
    if rc != 0:
        raise RuntimeError(f"resident compile failed with rc={rc}")


def render_markdown(hw: dict, rows: list[dict]) -> str:
    lines = [
        "# Blood GPU Compiler — RTX 5080 Benchmarks",
        "",
        f"- **GPU**: {hw['gpu']}",
        f"- **CPU**: {hw['cpu']}",
        f"- **Oracle**: `{hw['blood']}`",
        f"- **Commit**: `{hw['git_rev']}` (host loadavg at start: `{hw.get('loadavg', 'n/a')}`)",
        "",
        "## 1. End-to-End Compilation Time & Throughput",
        "",
        "> **Parallelism model**: `blood-gpu` is data-parallel across bytes/tokens in the frontend (DFA scan, classification, delimiter radix sort, parallel item discovery) and parallel across functions/declarations in the middle-end and x86-64 ELF backend (1 function per warp up to 1,280 items, 64 per block above that; two-pass measured in-place ELF emission with no intermediate code buffer). Single monolithic functions (e.g., `large-1fn`, 400 statements in one body) execute on one GPU thread and are not intra-function parallel.",
        ">",
        "> **Comparison basis**: **Fresh vs Fresh** compares cold `blood --dev` (empty store) against cold `blood-gpu` process startup + compile. **Warm vs Warm** compares cached `blood --dev` repeat (incremental cache hit on unchanged source) against resident `blood-gpu --server` (full from-scratch recompile on every request). **Warm GPU vs Fresh CPU** is listed as a secondary column.",
        "",
        "| Workload | Kind | Files | Funcs | LOC | Bytes | CPU `--dev` Fresh | CPU `--dev` Cached | CPU `--release` | GPU Cold | **GPU Resident** | Device GPU | Host I/O (R+W) | Fresh vs Fresh | Warm vs Warm | Warm GPU vs Fresh CPU | Throughput (LOC/s) |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in rows:
        rel = f"{r['cpu_llvm_fresh_ms']:.1f} ms" if r["cpu_llvm_fresh_ms"] is not None else "—"
        prof = r.get("profile") or {}
        dev_str = f"{prof['device_total_ms']:.3f} ms" if "device_total_ms" in prof else "—"
        hm = prof.get("host_ms", {})
        io_str = f"{hm.get('read', 0.0) + hm.get('write', 0.0):.3f} ms" if hm else "—"
        quiet = r.get("quiet", True)
        cpu_fresh = r["cpu_dev_fresh_ms"]
        cpu_rep = r["cpu_dev_repeat_ms"]
        cpu_fresh_str = f"{cpu_fresh:.1f} ms" if cpu_fresh is not None else "—"
        cpu_rep_str = f"{cpu_rep:.1f} ms" if cpu_rep is not None else "—"
        if quiet and cpu_fresh is not None and r["gpu_cold_ms"] > 0 and r["gpu_resident_ms"] > 0:
            fresh_str = f"**{cpu_fresh / r['gpu_cold_ms']:.2f}x**"
            warm_str = f"**{cpu_rep / r['gpu_resident_ms']:.1f}x**"
            vs_dev_str = f"{cpu_fresh / r['gpu_resident_ms']:.1f}x"
        else:
            tag = "—" if cpu_fresh is None else "noisy"
            fresh_str = warm_str = vs_dev_str = tag
        lines.append(
            f"| `{r['name']}` | {r['kind']} | {r['files']} | {r['functions']} | {r['lines']:,} | {r['bytes']:,} | "
            f"{cpu_fresh_str} | {cpu_rep_str} | {rel} | "
            f"{r['gpu_cold_ms']:.1f} ms | **{r['gpu_resident_ms']:.3f} ms** | "
            f"{dev_str} | {io_str} | "
            f"{fresh_str} | {warm_str} | {vs_dev_str} | {r['loc_per_sec']:,} |"
        )

    prof_rows = [r for r in rows if r.get("profile")]
    if prof_rows:
        lines.extend([
            "",
            "## 2. Host vs Device Breakdown (Resident Median, ms)",
            "",
            "| Workload | Host Read | Host Upload | GPU Compile (Device) | Host Download | Host Write | **Host Total** | Device Share |",
            "|---|---:|---:|---:|---:|---:|---:|---:|",
        ])
        for r in prof_rows:
            p = r["profile"]
            hm = p["host_ms"]
            dev_t = p["device_total_ms"]
            host_t = p["host_total_ms"]
            share = (100.0 * dev_t / host_t) if host_t > 0 else 0.0
            lines.append(
                f"| `{r['name']}` | {hm.get('read', 0.0):.3f} | {hm.get('upload', 0.0):.3f} | "
                f"**{dev_t:.3f}** | {hm.get('download', 0.0):.3f} | {hm.get('write', 0.0):.3f} | "
                f"**{host_t:.3f}** | {share:.1f}% |"
            )

        lines.extend([
            "",
            "## 3. Per-Stage CUDA Kernel Breakdown (Resident Median, ms)",
            "",
        ])
        dev_keys = list(prof_rows[0]["profile"]["device_ms"].keys())
        header = "| Workload | " + " | ".join(dev_keys) + " | **Device Total** |"
        sep = "|---|" + "|".join(["---:"] * (len(dev_keys) + 1)) + "|"
        lines.extend([header, sep])
        for r in prof_rows:
            dm = r["profile"]["device_ms"]
            vals = " | ".join(f"{dm.get(k, 0.0):.3f}" for k in dev_keys)
            lines.append(
                f"| `{r['name']}` | {vals} | **{r['profile']['device_total_ms']:.3f}** |"
            )

    lines.extend([
        "",
        "## 4. Emitted Linux x86-64 ELF Size & Execution Time",
        "",
        "| Workload | `blood-gpu` ELF | `blood --dev` ELF | `blood-gpu` Exec | `blood --dev` Exec | Exit Code |",
        "|---|---:|---:|---:|---:|---:|",
    ])
    for r in rows:
        cpu_elf = f"{r['cpu_elf_bytes']:,} B" if r["cpu_elf_bytes"] is not None else "—"
        cpu_exec = f"{r['cpu_exec_ms']:.3f} ms" if r["cpu_exec_ms"] is not None else "—"
        lines.append(
            f"| `{r['name']}` | {r['gpu_elf_bytes']:,} B | {cpu_elf} | "
            f"{r['gpu_exec_ms']:.3f} ms | {cpu_exec} | {r['result_rc']} |"
        )

    lines.append("")
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser(description="RTX 5080 benchmark suite for blood-gpu")
    ap.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU, help="Path to blood-gpu binary")
    ap.add_argument("--skip-llvm", action="store_true", help="Skip slow LLVM --release oracle runs")
    ap.add_argument("--interleaved", action="store_true", help="Interleave GPU and CPU rounds with load1 sampling")
    ap.add_argument("--rounds", type=int, default=5, help="Rounds for --interleaved mode")
    ap.add_argument("--quiet-threshold", type=float, default=4.0, help="Max load1 to consider host quiet for CPU ratios")
    ap.add_argument("--scale", action="store_true", help="Include >4 MiB source and large-body scaling stress workloads")
    ap.add_argument("--gpu-only", action="store_true", help="Skip CPU oracle timings (verify GPU ELF exit code only)")
    ap.add_argument("--filter", type=str, default=None, help="Only run workloads whose name contains substring")
    ap.add_argument("--lock", action="store_true", help="Serialize GPU access using .local/gpu.lock")
    ap.add_argument("--out-json", type=Path, default=BENCH_DIR / "results.json")
    ap.add_argument("--out-md", type=Path, default=BENCH_DIR / "results.md")
    args = ap.parse_args()
    args.gpu = V.resolve_cli_path(args.gpu)
    args.out_json = V.resolve_cli_path(args.out_json)
    args.out_md = V.resolve_cli_path(args.out_md)

    hw = hardware_info()
    with V.gpu_lock(args.lock):
        has_profile = detect_profile_support(args.gpu)
        print(f"Hardware: {hw['gpu']} | {hw['cpu']} | profile={has_profile} | rev={hw['git_rev']}", flush=True)

        workloads = []
        # 1. Realistic Blood corpus programs
        corpus_dir = ROOT / "tests/corpus"
        mc_dir = corpus_dir / "multi_compiler"
        if mc_dir.is_dir():
            mc_src = {f.name: f.read_bytes() for f in sorted(mc_dir.glob("*.blood"))}
            workloads.append(("corpus/multi_compiler", "corpus", mc_src, 14, None))
        for cname, fns in [("ast_eval_payloads", 9), ("vm_eval", 12), ("lexer_slice", 10), ("algorithms", 10)]:
            cf = corpus_dir / f"{cname}.blood"
            if cf.exists():
                workloads.append((f"corpus/{cname}", "corpus", {cf.name: cf.read_bytes()}, fns, None))

        large_f = ROOT / "tests/large.blood"
        if large_f.exists():
            workloads.append(("large-1fn", "monolith", {large_f.name: large_f.read_bytes()}, 1, None))

        # 2. Rich Blood feature scaling (structs, enums, match, arrays, loops, services/layers, generics)
        for mods, per_mod in [(4, 8), (16, 16), (32, 32)]:
            rich_src = generate_rich(mods, per_mod)
            fn_total = 3 + mods * (per_mod + 1) + 1  # id + apply_mode + layers + mod fns + main
            workloads.append((f"rich-{mods*per_mod}", "rich", rich_src, fn_total, None))

        # 3. Synthetic call-tree scaling
        for depth, fcount in [(1, 1), (7, 1), (10, 1), (10, 16), (12, 32), (13, 32), (14, 32), (15, 32)]:
            src, exp = generate_tree(depth, fcount)
            workloads.append((f"tree-{2**depth}-{fcount}f", "tree", src, 2**depth, exp))

        # 4. Extended scaling (>4 MiB source & large single-function bodies)
        if args.scale:
            for stmts in (1000, 4000):
                src, exp = generate_large_body(stmts)
                workloads.append((f"large-body-{stmts}", "monolith", src, 1, exp))
            for depth, fcount in [(16, 64), (17, 64)]:
                src, exp = generate_tree(depth, fcount)
                workloads.append((f"tree-{2**depth}-{fcount}f", "tree", src, 2**depth, exp))
            for mods, per_mod in [(64, 64), (64, 128)]:
                rich_src = generate_rich(mods, per_mod)
                fn_total = 3 + mods * (per_mod + 1) + 1
                workloads.append((f"rich-{mods*per_mod}", "rich", rich_src, fn_total, None))

        if args.filter:
            workloads = [w for w in workloads if args.filter in w[0]]

        args.out_json.parent.mkdir(parents=True, exist_ok=True)
        args.out_md.parent.mkdir(parents=True, exist_ok=True)
        rows = []
        for name, kind, src, fn_count, exp in workloads:
            row = benchmark_workload(
                name=name,
                kind=kind,
                sources=src,
                fn_count=fn_count,
                gpu_bin=args.gpu,
                has_profile=has_profile,
                run_llvm=(not args.skip_llvm and not args.gpu_only and fn_count <= 1060),
                expected_rc=exp,
                interleaved=args.interleaved,
                rounds=args.rounds,
                quiet_threshold=args.quiet_threshold,
                gpu_only=args.gpu_only,
            )
            if row is not None:
                rows.append(row)
                args.out_json.write_text(json.dumps(dict(hardware=hw, has_profile=has_profile, workloads=rows), indent=2) + "\n")
                args.out_md.write_text(render_markdown(hw, rows))
        print(f"\nWrote {args.out_json} and {args.out_md} ({len(rows)} workloads)", flush=True)


if __name__ == "__main__":
    main()
