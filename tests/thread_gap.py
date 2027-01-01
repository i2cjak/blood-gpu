"""Run under bench/gpu.sh check. Only the generated child has an address limit."""
import argparse
from pathlib import Path
import resource
import subprocess
import sys
import tempfile

from thread_worker import LIB, COMPUTE, GOOD

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V


def observed(exe, limit=None):
    def cap():
        size = limit << 20
        resource.setrlimit(resource.RLIMIT_AS, (size, size))

    p = subprocess.run([exe], capture_output=True, timeout=20,
                       preexec_fn=cap if limit else None)
    return p.returncode, p.stdout, p.stderr


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gpu', default='build/blood-gpu')
    args = parser.parse_args()
    source = (ROOT / 'tests/thread_gaps/unused_spawn.blood').read_text()
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        oracle = root / 'reference'
        V.package(oracle, {'main.blood': source.encode()})
        for mode in ['dev', 'release']:
            V.run(V.oracle(db='store_' + mode, mode=mode), oracle)
            result = observed(oracle / ('cpu_' + mode))
            assert result == GOOD, (mode, result)
            print(mode, result)
        lib = root / 'lib'
        lib.mkdir()
        (lib / 'worker.blood').write_text(LIB + COMPUTE + '\n')
        # Keep the allocation loop identical. Only the unused creator needs
        # the private binding until the public provider is supported.
        loop = source[source.index('fn sample('):]
        unused = 'fn unused() -> u64 { std.rt.worker.start() }\n'
        for name, program, limit, expected in [
            ('ordinary', loop, 160, GOOD),
            ('ordinary_long', loop.replace('5000u64', '10000u64')
             .replace('12497500', '49995000'), 160, GOOD),
            ('unused_room', unused + loop, 256, GOOD),
            ('unused_small', unused + loop, 160, GOOD),
            ('unused_long', unused + loop.replace('5000u64', '10000u64')
             .replace('12497500', '49995000'), 160, GOOD),
            ('fallback', 'pub fn main() -> u8 { assert(std.rt.worker.start() == 11)\n11 }',
             110, (11, b'', b'')),
        ]:
            src = root / (name + '.blood')
            src.write_text(program)
            exe = root / name
            subprocess.run([args.gpu, '--std', lib, exe, src], check=True, timeout=90)
            got = observed(exe, limit)
            assert got == expected, (name, got)
            print(name, limit, got)


if __name__ == '__main__':
    main()
