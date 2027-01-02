"""bench/gpu.sh check python3 tests/with_std.py [--gpu build/blood-gpu]

Compile tests/with_std/*.blood with --std ref/blood/std and compare what they
do with Blood's --dev and --release builds.

tests/with_std/gaps holds programs that still go wrong with --std. The first
line says why. They must keep failing: once one behaves, or is refused, this
fails too, so that the program moves up to the regular cases. Where Blood does
not let a program reach the function, `// want N` gives the exit code.
`// space N` runs a program with an address space of at most N GiB.
tests/with_std/refused holds programs that Blood runs and this compiler refuses.

Everything that needs the GPU comes first. Then its place in the queue of
bench/gpu.sh is given back, as Blood's builds take most of the time.
BLOOD_ANSWERS=FOLDER keeps what Blood did with a program, and a later run reads
it there as long as the program, Blood and these scripts are the same.
"""
import argparse
import ast
from concurrent.futures import ThreadPoolExecutor
import fcntl
import functools
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V
import slice_rebind

LIBRARIES = ["trait_defaults", "dotted_open"]
STD_LIBRARIES = ["generic_impl_layouts"]


def space(f):
    limit = re.search(r"^// space (\d+)", f.read_text(), re.M)
    return int(limit[1]) << 30 if limit else 0


def observe(exe, limit=0):
    """A trap counts by its category: Blood's --dev message adds the place and a backtrace."""
    code, out, err = V.observe(exe, limit)
    return code, out, b"blood trap: " + V.trap_category(err).encode() if code == 101 and V.trap_category(err) else err


def give_back():
    """Lets the next program of bench/gpu.sh check onto the GPU. A timing run keeps the card."""
    held = {}
    for fd in Path("/proc/self/fd").iterdir():
        try:
            held.setdefault(Path(os.readlink(fd)).name, int(fd.name))
        except OSError:
            continue
    slots = [name for name in held if re.fullmatch(r"gpu\.slot\d", name)]
    for name in slots + ["gpu.lock"] * bool(slots):
        if name in held:
            fcntl.flock(held[name], fcntl.LOCK_UN)


@functools.cache
def referee():
    """Stands for all that decides Blood's answer besides the program itself."""
    parts = [V.CPU, Path(V.__file__), Path(__file__)]
    return b"".join(hashlib.sha256(p.read_bytes()).digest() for p in parts)


def wanted(folder, f):
    """What Blood's build does, or an error text. Errors are never kept."""
    if not os.environ.get("BLOOD_ANSWERS"):
        return ask(folder, f)
    rel = f.relative_to(ROOT / "tests/with_std").as_posix()
    key = hashlib.sha256(referee() + rel.encode() + b"\0" + f.read_bytes()).hexdigest()
    kept = Path(os.environ["BLOOD_ANSWERS"], key)
    if kept.exists():
        return ast.literal_eval(kept.read_text())
    want = ask(folder, f)
    if not isinstance(want, str) or want in ("REJECT", "ACCEPT"):
        kept.parent.mkdir(parents=True, exist_ok=True)
        part = kept.with_name(f"{key}.{os.getpid()}.{folder.name}")
        part.write_text(repr(want))
        part.replace(kept)
    return want


def ask(folder, f):
    rel = f.parent.relative_to(ROOT / "tests/with_std").as_posix()
    if rel in ("reject", "gaps/reject"):
        V.package(folder, {f.name: f.read_bytes()})
        for mode in ("dev", "release"):
            built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
            if not built.returncode:
                return f"Blood --{mode} unexpectedly accepts it"
        return "REJECT"
    if rel in ("gaps/accept", "deadlock"):
        V.package(folder, {f.name: f.read_bytes()})
        for mode in ("dev", "release"):
            built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
            if built.returncode:
                return f"Blood --{mode} refuses accept gap: {built.stderr.decode(errors='replace')[:200]}"
        # Blood would wait indefinitely. Build both modes but only execute
        # the target, with the ten-second timeout in V.observe.
        if rel == "deadlock":
            return 101, b"", b"blood trap: deadlock\n"
        return "ACCEPT"
    want = re.search(r"^// want (\d+)", f.read_text(), re.M)
    if want:
        return int(want[1]), b"", b""
    V.package(folder, {f.name: f.read_bytes()})
    seen = []
    for mode, name in (("dev", "cpu_dev"), ("release", "cpu_release")):
        built = V.run(V.oracle(db=f"store_{mode}", mode=mode), folder, False)
        if built.returncode:
            return f"Blood --{mode} refuses it: {built.stderr.decode(errors='replace')[:200]}"
        seen.append(observe(folder / name, space(f)))
    return seen[0] if seen[0] == seen[1] else f"Blood's builds differ: {seen}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)
    here = ROOT / "tests/with_std"
    files = (sorted(here.glob("*.blood")) + sorted((here / "reject").glob("*.blood")) +
             sorted((here / "gaps").glob("*.blood")) + sorted((here / "gaps/accept").glob("*.blood")) +
             sorted((here / "gaps/reject").glob("*.blood")) + sorted((here / "refused").glob("*.blood")))
    files += sorted((here / "deadlock").glob("*.blood"))
    bad = 0
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp, ThreadPoolExecutor(4) as pool:
        folders = [Path(tmp, str(i)) for i in range(len(files))]
        for folder in folders:
            folder.mkdir()
        wants = [pool.submit(wanted, *pair) for pair in zip(folders, files)]
        requests = "".join(f"{d / 'gpu'}\t{f}\n" for d, f in zip(folders, files))
        server = subprocess.run([gpu, "--std", V.library(), "--server"], cwd=ROOT,
                                input=requests, capture_output=True, text=True, timeout=120)
        codes = re.findall(r"^\d+$", server.stdout, re.M)
        if len(codes) != len(files):
            sys.exit(f"the server answered {len(codes)} of {len(files)} requests: {server.stderr[:400]}")
        # Programs with a library of their own, kept like std: LIBRARIES name folders of tests/multi.
        built = {}
        for kind, names, base in (("library", LIBRARIES, "tests/multi"), ("std library", STD_LIBRARIES, "tests/with_std/multi")):
            for name in names:
                home = ROOT / base / name
                lib, out = Path(tmp, name), Path(tmp, name + "-gpu")
                lib.mkdir()
                if kind == "std library":
                    for entry in V.library().iterdir():
                        (lib / entry.name).symlink_to(entry)
                for f in home.glob("*.blood"):
                    if f.name != "main.blood":
                        (lib / f.name).write_bytes(f.read_bytes())
                built[kind, name, home] = subprocess.run([gpu, "--std", lib, out, home / "main.blood"],
                                                         capture_output=True, text=True, timeout=60)
        give_back()
        for f, folder, code, want in zip(files, folders, codes, wants):
            want = want.result()
            rel = f.parent.relative_to(here).as_posix()
            run = V.observe if rel == "deadlock" else observe
            got = run(folder / "gpu", space(f)) if code == "0" else f"refused with {code}"
            refused = rel == "refused"
            gap = refused or rel.startswith("gaps")
            if rel == "reject":
                fault = want if want != "REJECT" else ("" if code != "0" else f"expected refusal, got {got}")
            elif rel == "gaps/reject":
                fault = want if want != "REJECT" else ("gap closed; move it to reject/" if code != "0" else "")
            elif rel == "gaps/accept":
                fault = want if want != "ACCEPT" else ("gap closed; move it to the regular cases" if code == "0" else "")
            elif isinstance(want, str):
                fault = want
            elif refused:
                fault = "" if code == "1" else "gap closed; move it to the regular cases" if got == want \
                    else f"no longer refused, but wanted {want}, got {got}"
            elif gap:
                fault = "gap closed; move it to the regular cases" if got == want or code != "0" else ""
            else:
                fault = "" if got == want else f"wanted {want}, got {got}"
            bad += bool(fault)
            print(f"{'FAIL' if fault else 'KNOWN GAP' if gap else 'ok'} {f.stem}: {fault or got}", flush=True)
        for (kind, name, home), made in built.items():
            folder = Path(tmp, name + "-cpu")
            folder.mkdir()
            V.package(folder, {f.name: f.read_bytes() for f in home.glob("*.blood")})
            V.run(V.oracle(db="store_dev", mode="dev"), folder, False)
            want = V.observe(folder / "cpu_dev")
            got = V.observe(Path(tmp, name + "-gpu")) if made.returncode == 0 else made.stderr[:200]
            bad += got != want
            print(f"{'ok' if got == want else 'FAIL'} {kind} {name}: {got}" + ("" if got == want else f", wanted {want}"), flush=True)
    slice_rebind.check_results(files, codes, server.stderr)
    total = len(files) + len(LIBRARIES) + len(STD_LIBRARIES)
    print(f"with_std: {total - bad}/{total} as expected")
    return bad > 0


if __name__ == "__main__":
    sys.exit(main())
