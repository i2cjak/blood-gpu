"""From the worktree root, run

    bench/gpu.sh check python3 tests/reservation_trace.py build/blood-gpu

Requires Linux x86-64, nm, GDB and an unstripped compiler. Break at the
host entry to reserveTypes: the sixth integer argument (minimum slots)
is in r9d. Request zero is library initialization. No GPU instrumentation.
"""
from pathlib import Path
import re
import subprocess as sp
import sys
import tempfile

from full_table import BAD, MAIN, SLOTS, records


def symbol(binary, prefix):
    names = [row.split()[-1] for row in sp.check_output(['nm', binary], text=True).splitlines() if row]
    matches = [name for name in names if name.startswith(prefix) and '.' not in name]
    assert len(matches) == 1, (prefix, matches)
    return matches[0]


def trace(binary, folder, std):
    control = Path('tests/with_std/vec_filled_isolation.blood').read_text() if std else MAIN
    large = records(range(40000, 40000 + SLOTS + 1)) + MAIN
    growing = Path('tests/language/reject/copy_grows.blood').read_text()
    deep = 'struct TooDeep { x: ' + 'Option<'*60 + 'u8' + '>'*60 + ' }\n' + MAIN
    cases = [(control, False, False), (large, True, False), (control, False, False),
             (growing, True, True), (control, False, False), (BAD + MAIN, False, True),
             (deep, False, True), (control, False, False)]
    with (folder/'requests').open('w') as stream:
        for i, (source, _, _) in enumerate(cases):
            src = folder/f'{i}.blood'
            src.write_text(source)
            print(folder/f'{i}.out', src, sep='\t', file=stream)
    script = folder/'commands'
    script.write_text(f"""set pagination off
set confirm off
set print thread-events off
set $req=0
break *{symbol(binary, '_Z7compileR')}
commands
silent
set $req=$req+1
continue
end
break *{symbol(binary, '_Z12reserveTypes')}
commands
silent
printf "SLOTS %d %d\\n",$req,$r9d
continue
end
run {'--std ref/blood/std' if std else ''} --server < {folder}/requests
""")
    proc = sp.run(['gdb', '-nx', '-batch', '-x', script, binary],
                  text=True, capture_output=True, timeout=100, check=True)
    series = [[] for _ in range(len(cases)+1)]
    for req, slots in re.findall(r'SLOTS (\d+) (\d+)', proc.stdout):
        series[int(req)].append(int(slots))
    assert re.findall(r'^[01]$', proc.stdout, re.M) == [
        str(int(failed)) for _, _, failed in cases], proc
    reference = None
    for i, (source, retry, failed) in enumerate(cases):
        assert series[i+1] == ([SLOTS, 4*SLOTS] if retry else [SLOTS]), (i, series)
        exe = folder/f'{i}.out'
        if failed:
            assert not exe.exists()
            continue
        result = sp.run([exe], capture_output=True, timeout=5)
        assert (result.returncode, result.stdout, result.stderr) == (42, b'', b''), result
        if source == control:
            if reference is None:
                reference = exe.read_bytes()
            assert exe.read_bytes() == reference, i
    print('std' if std else 'plain', series, 'control ELF unchanged')


if __name__ == '__main__':
    for std in (False, True):
        with tempfile.TemporaryDirectory() as tmp:
            trace(Path(sys.argv[1]).resolve(), Path(tmp), std)
