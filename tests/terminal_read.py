"""std.os.term_exit_read_owned_once on a terminal in raw mode: which bytes arrive, and that the others stay.

bench/gpu.sh check python3 tests/terminal_read.py BINARY, or --blood for the programs Blood makes.
"""
import os, pty, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

SOURCE = ROOT / 'tests/capability/terminal_read.blood'


def check(name, program):
    master, slave = pty.openpty()
    child = subprocess.Popen([program], stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        ready = child.stdout.read(1)  # raw mode drops what was typed before
        if ready == b'r':
            os.write(master, bytes([200, 0, 255, 3]))
        out, err = child.communicate(timeout=20)
    finally:
        child.kill()
        os.close(master)
        os.close(slave)
    assert (ready, child.returncode, out, err) == (b'r', 42, b'', b''), (name, ready, child.returncode, out, err)
    print(name, 'passed: 1 empty read, 1 read of 4 bytes')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir=ROOT / 'build') as folder:
        output = Path(folder) / 'program'
        if sys.argv[1] == '--blood':
            V.package(Path(folder), {'main.blood': SOURCE.read_bytes()})
            package = Path(folder) / 'package.blood'
            package.write_text(package.read_text().replace('Package {', 'Package { ffi: Ffi {},', 1))
            for mode, name in (('dev', 'cpu_dev'), ('release', 'cpu_release')):
                built = V.run(V.oracle(db=f'store_{mode}', mode=mode), folder, False)
                assert not built.returncode, built.stderr.decode(errors='replace')
                check('Blood --' + mode, Path(folder) / name)
        else:
            subprocess.run([sys.argv[1], '--std', str(V.library()), str(output), str(SOURCE)], check=True, timeout=120)
            check(sys.argv[1], output)
