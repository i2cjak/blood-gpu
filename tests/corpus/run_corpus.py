"""Differential verifier for the extended Blood corpus (tests/corpus/)."""
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CORPUS = Path(__file__).resolve().parent
BUILD = ROOT / "build"
GPU = Path(os.environ.get("BLOOD_GPU_BIN", str(BUILD / "blood-gpu")))
CPU = ROOT / ".local/blood"

for name, folder in dict(
    TMPDIR="tmp",
    BLOOD_CACHE_DIR="cache/blood",
    XDG_CACHE_HOME="cache",
    CUDA_CACHE_PATH="cuda",
).items():
    os.environ[name] = str(ROOT / ".local" / folder)


def package(folder: Path, sources: dict[str, bytes]):
    sp.run(["git", "init", "-q", folder], check=True)
    (folder / "package.blood").write_text('Package { name: "corpus" }\n')
    files = []
    for name, data in sources.items():
        f = folder / name
        f.write_bytes(data)
        files.append(f)
    return files


def run_cmd(args, cwd):
    return sp.run(args, cwd=cwd, capture_output=True, timeout=120, check=False)


def resident(server, out_path: Path, files: list[Path]) -> int:
    server.stdin.write("\t".join(map(str, [out_path, *files])) + "\n")
    server.stdin.flush()
    return int(server.stdout.readline().strip())


def trap_category(stderr: bytes) -> str:
    first = stderr.decode(errors="replace").splitlines()
    if not first:
        return ""
    line = first[0].strip()
    # Both CPU blood and blood-gpu emit "blood trap: <category>..."
    if line.startswith("blood trap:"):
        rest = line[len("blood trap:"):].strip()
        return rest.split()[0] if rest else ""
    return line


def cases():
    for f in sorted(CORPUS.glob("*.blood")):
        yield f"corpus/{f.stem}", [f], True, False
    yield "corpus/multi_compiler", sorted((CORPUS / "multi_compiler").glob("*.blood")), True, False
    for f in sorted((CORPUS / "traps").glob("*.blood")):
        yield f"corpus/traps/{f.stem}", [f], True, True
    for f in sorted((CORPUS / "reject").glob("*.blood")):
        yield f"corpus/reject/{f.stem}", [f], False, False


def main():
    check_llvm = "--llvm" in sys.argv
    passed = 0
    failed = []
    with sp.Popen([str(GPU), "--server"], text=True, stdin=sp.PIPE, stdout=sp.PIPE) as server:
        for name, sources, valid, is_trap in cases():
            with tempfile.TemporaryDirectory(dir=BUILD) as work:
                folder = Path(work)
                files = package(folder, {f.name: f.read_bytes() for f in sources})
                cpu_dev = run_cmd([str(CPU), "--db", "store_dev", "build", "--dev", "main", "-o", "cpu_dev"], folder)
                gpu_rc = resident(server, folder / "gpu", files)

                if not valid:
                    ok = (cpu_dev.returncode != 0) and (gpu_rc != 0) and not (folder / "gpu").exists()
                    if ok:
                        print(f"PASS {name}: both rejected (cpu={cpu_dev.returncode}, gpu={gpu_rc})")
                        passed += 1
                    else:
                        print(f"FAIL {name}: cpu={cpu_dev.returncode} gpu={gpu_rc} exists={(folder/'gpu').exists()}")
                        failed.append(name)
                    continue

                if cpu_dev.returncode != 0 or gpu_rc != 0:
                    print(f"FAIL {name}: build failed cpu={cpu_dev.returncode} gpu={gpu_rc}")
                    if cpu_dev.stderr:
                        print("  cpu stderr:", cpu_dev.stderr.decode(errors="replace").strip())
                    failed.append(name)
                    continue

                r_cpu = run_cmd([str(folder / "cpu_dev")], folder)
                r_gpu = run_cmd([str(folder / "gpu")], folder)

                if is_trap:
                    c_cat = trap_category(r_cpu.stderr)
                    g_cat = trap_category(r_gpu.stderr)
                    ok = (
                        r_cpu.returncode == r_gpu.returncode
                        and r_cpu.stdout == r_gpu.stdout
                        and (not g_cat or c_cat == g_cat)
                    )
                else:
                    ok = (
                        r_cpu.returncode == r_gpu.returncode
                        and r_cpu.stdout == r_gpu.stdout
                        and r_cpu.stderr == r_gpu.stderr
                    )

                if ok and check_llvm:
                    cpu_llvm = run_cmd([str(CPU), "--db", "store_llvm", "build", "main", "-o", "cpu_llvm"], folder)
                    if cpu_llvm.returncode != 0:
                        ok = False
                        print(f"FAIL {name}: llvm build failed")
                    else:
                        r_llvm = run_cmd([str(folder / "cpu_llvm")], folder)
                        if is_trap:
                            ok = (r_llvm.returncode == r_gpu.returncode) and (r_llvm.stdout == r_gpu.stdout)
                        else:
                            ok = (
                                r_llvm.returncode == r_gpu.returncode
                                and r_llvm.stdout == r_gpu.stdout
                                and r_llvm.stderr == r_gpu.stderr
                            )

                if ok:
                    if is_trap:
                        print(f"PASS {name}: rc={r_gpu.returncode} trap={trap_category(r_gpu.stderr)!r} (cpu={trap_category(r_cpu.stderr)!r})")
                    else:
                        out_preview = r_gpu.stdout.decode(errors="replace").strip().replace("\n", " | ")
                        print(f"PASS {name}: rc={r_gpu.returncode} stdout={out_preview!r}")
                    passed += 1
                else:
                    print(
                        f"FAIL {name}: cpu=(rc={r_cpu.returncode}, out={r_cpu.stdout!r}, err={r_cpu.stderr[:80]!r}) "
                        f"gpu=(rc={r_gpu.returncode}, out={r_gpu.stdout!r}, err={r_gpu.stderr[:80]!r})"
                    )
                    failed.append(name)

    print(f"\nCorpus summary: {passed} passed, {len(failed)} failed")
    if failed:
        sys.exit(1)


if __name__ == "__main__":
    main()
