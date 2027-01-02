"""Run via bench/gpu.sh check python3 tests/thread_reach.py GPU BASE.

Trace unstripped Linux x86-64 binaries. Compare each server request separately
so a stale worker bit can't hide behind matching aggregate launch counts.
"""
import argparse
import os
import re
import shlex
from pathlib import Path
import subprocess as sp
import tempfile

from thread_worker import COMPUTE, LIB, NORMAL, GOOD

TRACE = r'''set pagination off
set confirm off
set debuginfod enabled off
set print demangle off
starti COMMAND
break *START
commands
silent
printf "REQUEST\n"
continue
end
break *__cudaLaunchKernel
commands
silent
printf "ENTRY "
info symbol *(void**)$rsp
continue
end
break *cudaMemcpy
commands
silent
if $rcx == 2
printf "READ %lu\n", $rdx
end
continue
end
continue
'''


def start(gpu):
    """The function that each request of a server enters once: request(), or compile() in compilers before it."""
    names = [line.split()[-1] for line in sp.run(['nm', gpu], capture_output=True, text=True, check=True).stdout.splitlines()]
    for wanted in (r'_ZL7requestSt6vector\w+', r'_ZL?7compileRKSt6vector\w+'):
        if found := [n for n in names if re.fullmatch(wanted, n)]:
            return found[0]
    raise RuntimeError(f'{gpu} has no symbol for a request')


def capture(args, **kwargs):
    try:
        result = sp.run(args, text=True, capture_output=True, **kwargs)
    except sp.TimeoutExpired as exc:
        raise RuntimeError(f'{exc}\nstderr: {exc.stderr!r}') from exc
    if result.returncode:
        raise RuntimeError(f'{args} exited {result.returncode}\n{result.stderr}')
    return result


def trace(root, gpu, lib, order):
    requests = root / 'requests'
    outputs = [root / f'trace{i}' for i in range(len(order))]
    for out in outputs:
        out.unlink(missing_ok=True)
    requests.write_text(''.join(
        f"{'--check' if check else out}\t{root / (name + '.blood')}\n"
        for out, (name, check) in zip(outputs, order)))
    script = root / 'trace.gdb'
    args = [gpu, *(['--std', lib] if lib else []), '--server']
    command = shlex.join(map(str, args[1:])) + ' < ' + shlex.quote(str(requests))
    script.write_text(TRACE.replace('COMMAND', command).replace('START', start(gpu)))
    p = capture(['gdb', '-nx', '-batch', '-x', script, '--args', *args],
                timeout=180)
    assert 'exited normally' in p.stdout, (p.stdout[-500:], p.stderr)
    events = []
    for line in p.stdout.splitlines():
        if line == 'REQUEST':
            events.append([])
        elif events and line.startswith('ENTRY '):
            assert 'No symbol' not in line, line
            events[-1].append('ENTRY ' + kernel(line.split(' in section')[0].split(' + ')[0][6:]))
        elif events and line.startswith('READ '):
            events[-1].append(line)
    assert len(events) == len(order), (events, p.stdout[-1000:], p.stderr)
    assert [x for x in p.stdout.splitlines() if x in ('0', '1', '2')] == ['0'] * len(order), p.stderr
    for out, (_, check), row in zip(outputs, order, events):
        assert out.exists() == (not check)
        assert any(x.startswith('READ ') for x in row) and any(x.startswith('ENTRY ') for x in row)
    return events


def kernel(symbol):
    """The name of one of our kernels without its parameters, which may differ from those of BASE."""
    m = re.search(r'__device_stub__Z(\d+)', symbol)
    return symbol[m.end():m.end() + int(m[1])] if m else symbol


def launch_checks(root, gpu, base, lib):
    plain = [('ordinary', False), ('ordinary', True)]
    for label, library in [('direct', None), ('std', 'ref/blood/std'), ('unused', lib)]:
        reference = trace(root, base, library, plain)
        current = trace(root, gpu, library, plain)
        for old, new in zip(reference, current, strict=True):
            # No launch more or less than BASE, and nothing read back that BASE does not read.
            assert [x for x in old if x[:4] != 'READ'] == [x for x in new if x[:4] != 'READ'], (label, old, new)
            rest = iter(old)
            assert all(x in rest for x in new), (label, old, new)
        print(label, 'same launches as BASE, no further read', [len(r) for r in reference], [len(r) for r in current], flush=True)
        reference = current
    for first in [True, False]:
        order = [('worker', False), plain[0], ('worker', True), plain[0], plain[1]]
        if not first:
            order.insert(0, plain[0])
        for (name, check), row in zip(order, trace(root, gpu, lib, order)):
            if name == 'ordinary':
                assert row == reference[int(check)], row
                continue
            workers = [s for s in row if 'Worker' in s]
            assert len(workers) == (1 if check else 2) and 'selectWorker' in workers[0], workers
            if not check:
                assert 'finishWorker' in workers[1]
            reads = [s for s in row if s.startswith('READ ')]
            expected = [s for s in reference[int(check)] if s.startswith('READ ')]
            if not check:  # Executables have different sizes.
                reads.pop()
                expected.pop()
            assert reads == expected + expected[-1:], (reads, expected)
    print('both traced worker orders passed', flush=True)


def exercise(root, gpu, lib, count):
    images = {}
    for turn in range(count):
        order = ['worker', 'ordinary', 'check', 'ordinary', 'refused', 'ordinary',
                 'stale', 'ordinary', 'badcheck', 'ordinary', 'both', 'error', 'ordinary']
        if turn % 2:
            order.insert(0, 'ordinary')
        stale = root / 'stale'
        stale.write_bytes(b'previous output')
        stale.chmod(0o755)
        os.utime(stale, (100, 100))
        before = stale.stat()
        jobs = []
        for i, name in enumerate(order):
            out = root / f'out{turn}-{i}'
            if name in ('badcheck', 'check'):
                out = '--check'
            elif name == 'stale':
                out = stale
            src = {'check': 'worker', 'badcheck': 'refused', 'stale': 'refused'}.get(name, name)
            jobs.append((out, root / (src + '.blood')))
        p = capture([gpu, '--std', lib, '--server'],
                   input=''.join(f'{out}\t{src}\n' for out, src in jobs), timeout=90)
        errors = p.stderr.splitlines()
        assert len(errors) == 5 and errors[0] == errors[1] == errors[2], p.stderr
        assert errors[3] == errors[4] and errors[3] != errors[0], p.stderr
        assert errors[3].endswith('byte ' + str((root/'error.blood').read_bytes().index(b'absent'))), p.stderr
        codes = p.stdout.split()
        assert len(codes) == len(order)
        for name, code, (out, _) in zip(order, codes, jobs):
            ok = name in ('ordinary', 'worker', 'check')
            assert code == ('0' if ok else '1'), (name, code, p.stderr)
            if out == '--check':
                continue
            if out == stale:
                assert stale.read_bytes() == b'previous output'
                assert (before.st_ino, before.st_mtime_ns) == (stale.stat().st_ino, stale.stat().st_mtime_ns)
            elif not ok:
                assert not out.exists()
            else:
                data = out.read_bytes()
                assert images.setdefault(name, data) == data
                run = sp.run([out], capture_output=True, timeout=10)
                assert (run.returncode, run.stdout, run.stderr) == GOOD, run
    print(count, 'servers passed, stable images and refusal recovery', flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('gpu')
    parser.add_argument('base')
    parser.add_argument('--count', type=int, default=20)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        lib = root / 'lib'
        lib.mkdir()
        (lib/'worker.blood').write_text(LIB + COMPUTE +
            '\n@budget(max_heap_allocs: 0)\npub fn limited() -> u64 { 42 }\n')
        refused = NORMAL + 'assert(std.rt.worker.limited() == 42)\n'
        error = 'let a = absent()\nlet b = another_missing()\n'
        for name, body in [('ordinary', ''), ('worker', NORMAL), ('refused', refused),
                           ('both', error + refused), ('error', error)]:
            (root / (name + '.blood')).write_text('pub fn main() -> u8 {\n' + body + '42\n}\n')
        exercise(root, args.gpu, lib, args.count)
        launch_checks(root, args.gpu, args.base, lib)


if __name__ == '__main__':
    main()
