"""Compare refinement guards across loop edges and writes with both Blood modes."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V


def program(body, pressure=False):
    # At 30 copies the three-dimensional array consumes two index locals
    # per copy plus the let binding. heapMark has fewer than five slots
    # left. Text padding gives the copy loops enough IR space (see shape).
    setup = ""
    if pressure:
        setup = 'let pad = "' + 'p' * 800 + '"\n'
        setup += ''.join(f'let q{i} = a\n' for i in range(30))
    return f"""type Nz = u64 where self != 0
fn take(v: Nz) -> u8 {{ if v == 0 {{ 1 }} else {{ 42 }} }}
fn clear(mut x: u64) {{ x = 0 }}
fn call(f: u64 -> ()) {{ f(0) }}
fn demo(y: u64, a: [[[u8; 1]; 1]; 1]) -> u8 {{
 let x = y
 let s = 0u8
 let n = 0u64
 {setup}
 {body}
 s
}}
pub fn main() -> u8 {{ demo(1, [[[7u8]]]) }}
"""


def cases():
    guard = 'if x != 0 { s = take(x) }'
    yield 'plain', program(guard), True
    yield 'before', program('x = 1\n' + guard), False
    yield 'after', program(guard + '\nx = 0'), False
    yield 'else', program(guard + ' else { x = 0 }'), False
    yield 'mut', program(guard + '\nclear(mut x)'), False
    yield 'closure', program(guard + '\ncall({ a => x = a })'), False
    for shape, wrapper in [
        ('loop', 'if x != 0 { loop { BODY } }'),
        ('nested', 'if x != 0 { loop { loop { BODY }\n break } }'),
        ('for', 'if x != 0 { for _ in 0..2 { BODY } }'),
        ('while', 'if x != 0 { while n < 2 { BODY } }'),
        ('recheck', 'while x != 0 { BODY }'),
        ('fresh', 'loop { if x != 0 { BODY } else { break } }'),
    ]:
        for kind, change in [('read', ''), ('write', 'x = 0'), ('mut', 'clear(mut x)'),
                             ('closure', 'call({ a => x = a })')]:
            body = 's = take(x)\n' + change + '\nn += 1\nif n == 2 { break }\ncontinue'
            code = wrapper.replace('BODY', body)
            yield shape + '-' + kind, program(code), shape in ('recheck', 'fresh') and not change
            if shape == 'loop' and kind in ('read', 'write'):
                yield 'pressure-' + kind, program(code, True), False
                yield 'control-' + kind, program(code.replace('take(x)', '42'), True), True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpu', type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        requests = []
        programs = list(cases())
        for name, source, accepted in programs:
            folder = Path(tmp, name)
            V.package(folder, {'main.blood': source.encode()})
            for mode in ('dev', 'release'):
                p = V.run(V.oracle(mode=mode), folder, False)
                if accepted:
                    assert not p.returncode, (name, mode, p.stderr[:300])
                    assert V.observe(folder / ('cpu_' + mode)) == (42, b'', b''), name
                else:
                    assert p.returncode and b'type_mismatch' in p.stderr, (name, mode, p.stderr[:300])
            requests.append(f"{folder}/gpu\t{folder}/main.blood\n")
        result = subprocess.run([gpu, '--server'], input=''.join(requests), text=True,
                                capture_output=True, check=True, timeout=60)
        diagnostics = iter(result.stderr.splitlines())
        failures = []
        for (name, _, accepted), rc in zip(programs, result.stdout.splitlines(), strict=True):
            if rc == '0':
                got = V.observe(Path(tmp, name, 'gpu'))
                if not accepted or got != (42, b'', b''):
                    failures.append((name, got))
            else:
                reason = next(diagnostics, '')
                if accepted or rc != '1' or not reason.startswith('type mismatch'):
                    failures.append((name, reason))
        assert not failures, failures
        print(f'{len(programs)} refined guard cases matched both Blood modes')


if __name__ == '__main__':
    main()
