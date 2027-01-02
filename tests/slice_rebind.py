"""bench/gpu.sh check python3 tests/slice_rebind.py BINARY

Check that slice rebind negatives fail for a live view (error 13).
The with_std runner also checks these diagnostics in its existing batch.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V


def expects_live_view(f):
    return (f.parent.parts[-2:] == ('with_std', 'reject') and f.stem.startswith('slice_rebind_')
            and f.stem != 'slice_rebind_branch_write')  # immutable parameter, error 12


def check_results(files, codes, stderr):
    # The server writes one diagnostic per refusal. Ignore optional arena logs.
    messages = iter(line for line in stderr.splitlines() if ' at byte ' in line)
    checked = 0
    for f, code in zip(files, codes, strict=True):
        msg = next(messages, '') if code != '0' else ''
        if expects_live_view(f):
            assert code == '1' and msg.startswith('value changed while a view of it is live at byte '), (f, code, msg)
            checked += 1
    assert checked >= 8, checked
    print(checked, 'live-view diagnostics passed')


def check(gpu):
    folder = Path(__file__).resolve().parent / 'with_std' / 'reject'
    files = sorted(f for f in folder.glob('*.blood') if expects_live_view(f))
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        req = ''.join(f'{tmp}/{f.stem}\t{f}\n' for f in files)
        p = subprocess.run([gpu, '--std', V.library(), '--server'], input=req,
                           capture_output=True, text=True, timeout=120, check=True)
        check_results(files, p.stdout.splitlines(), p.stderr)


if __name__ == '__main__':
    check(sys.argv[1])
