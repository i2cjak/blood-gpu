"""Compare scratch buffers with Blood, then inspect every word after wiping."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V
import raw_sources

CHECK = """
priv fn testBITS(n: u64) -> u8 {
    let s = std.rt.ScratchUBITS.new(n)
    defer std.rt.ScratchUBITS.wipe(move s)
    let xs = s.as_slice_mut()
    if xs.len != n { return 1 }
    for i in 0..n { if xs[i] != 0 { return 2 }; xs[i] = std.uBITS.MAX }
    for i in 0..n { if xs[i] != std.uBITS.MAX { return 3 } }
    0
}
"""
PROBE = """
pub fn std.mem.scratch_check() -> u8 {
    for n in [0u64, 1, 16383, 16384, 16385, 32767, 32768, 32769] {
        if test32(n) != 0 { return 4 }
        if test64(n) != 0 { return 5 }
    }
    42
}
"""
MAIN = 'pub fn main() -> u8 { std.mem.scratch_check() }\n'


def observe(exe):
    run = subprocess.run([exe], capture_output=True, timeout=15)
    return run.returncode, run.stdout, run.stderr


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpu', type=Path, default=V.DEFAULT_GPU)
    args = parser.parse_args()
    raw_sources.check(V.library())
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        root = Path(tmp).resolve()
        lib, app = root / 'std', root / 'app'
        shutil.copytree(V.library(), lib)
        app.mkdir()
        (root / 'workspace.blood').write_text('Workspace { members: ["std", "app"] }\n')
        (app / 'package.blood').write_text('Package { name: "app", entry: "app.main" }\n')
        (app / 'main.blood').write_text('namespace app\n' + MAIN)
        body = ''.join(CHECK.replace('BITS', width) for width in ('32', '64'))
        (lib / 'rt/probe.blood').write_text('namespace std.rt\n' + body + PROBE)
        V.run(['git', 'init', '-q'], root)
        cmd = [V.CPU, '--db', 'st']
        V.run(cmd + ['load', '.'], root)
        for mode in ('dev', 'release'):
            V.run(cmd + ['build', '--' + mode, 'app.main', '-o', mode], root)
            result = observe(root / mode)
            assert result == (42, b'', b''), (mode, result)
        (root / 'main.blood').write_text(MAIN)
        scratch = lib / 'rt/scratch.blood'
        source = scratch.read_text()
        wipe = 'std.mem.volatile_zero_slice(mut view)'
        assert source.count(wipe) == 2
        with V.gpu_lock(True):
            for inspect in (False, True):
                if inspect:
                    # Read the view before the buffer dies. A fresh allocation
                    # would conceal a skipped wipe because it starts zeroed.
                    scratch.write_text(source.replace(wipe, wipe +
                        '\n        for i in 0..n { assert view[i] == 0 }'))
                exe = root / ('checked' if inspect else 'gpu')
                subprocess.run([args.gpu.resolve(), '--std', lib, exe, root / 'main.blood'],
                               check=True, timeout=90)
                result = observe(exe)
                assert result == (42, b'', b''), (inspect, result)
    print('ScratchU32 and ScratchU64 matched both Blood modes at 8 lengths and wiped every item')


if __name__ == '__main__':
    main()
