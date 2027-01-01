"""bench/gpu.sh check python3 tests/indirect_args.py [--gpu build/blood-gpu]"""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        # Runs a program with all that a signal may overwrite overwritten after each instruction.
        stepper = Path(tmp, "redzone")
        subprocess.run(["cc", "-O2", "-o", stepper, ROOT / "tests/redzone.c"], check=True)

        def compile_gpu(src):
            return subprocess.run([gpu, "--std", V.library(), src.parent / "gpu", src],
                                  capture_output=True, text=True, timeout=120)

        for source, expected in (
            ("tests/with_std/indirect_call.blood", 95),
            ("tests/semantics/indirect_args.blood", 42),
            ("tests/semantics/indirect_area.blood", 42),
            ("tests/semantics/indirect_limit.blood", 42),
        ):
            program = ROOT / source
            name = program.stem
            folder = Path(tmp, name)
            folder.mkdir()
            src = program.read_bytes()
            files = V.package(folder, {"main.blood": src})
            for mode in ("dev", "release"):
                V.run(V.oracle(mode=mode), folder)
                result = V.run([folder / ("cpu_" + mode)], folder, False)
                assert (result.returncode, result.stdout, result.stderr) == (expected, b"", b""), result
            built = compile_gpu(files[0])
            assert built.returncode == 0, built.stderr
            result = V.run([folder / "gpu"], folder, False)
            assert (result.returncode, result.stdout, result.stderr) == (expected, b"", b""), result
            result = V.run([stepper, folder / "gpu"], folder, False)
            assert result.returncode == expected, ("overwritten below the red zone", result)
            print(name, "dev, release, GPU agree;", result.stderr.decode().strip())

        # The 16-word boundary is exercised by indirect_limit above. A seventh
        # syscall argument is invalid even though RtCallC can pass it.
        for label, signature in [
            ("17 C words", '@indirect fn go(fp: u64, ' + ', '.join(
                f'b{i}: [u8]' for i in range(8)) + ', last: u64) -> u64;'),
            ("7 syscall words", 'fn go(n: i64, ' + ', '.join(
                f'a{i}: u64' for i in range(7)) + ') -> i64 = "syscall";'),
        ]:
            files[0].write_text('extern service Raw {\n    ' + signature +
                                '\n}\npub fn main() -> u8 { 7 }\n')
            built = compile_gpu(files[0])
            assert built.returncode == 1, (label, built)
            print(label, "refused", built.stderr.strip())


if __name__ == "__main__":
    main()
