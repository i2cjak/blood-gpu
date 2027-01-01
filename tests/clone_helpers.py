"""Ensure the second layout after clone generation emits only requested helpers."""
from pathlib import Path
import argparse
import os
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def blob(header):
    source = (ROOT / 'src' / header).read_text().split('] = {', 1)[1].split('};', 1)[0]
    return bytes(int(x, 16) for x in re.findall(r'0x([\da-fA-F]{2})', source))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpu', type=Path, default=ROOT/'build/blood-gpu')
    args = parser.parse_args()
    helpers = [blob('x86_float_fmt.cuh'), blob('x86_localtime.cuh')]
    assert all(helpers)
    clone = (ROOT/'tests/language/clone_branching.blood').read_text().split('pub fn main')[0]
    zone = (ROOT/'tests/semantics/localtime_test.blood').read_text().split('pub fn main')[0]
    cases = []
    for count in range(8):
        # Vary the low bits of the first image size independently of the helpers.
        pad = 'a' * count
        cases.append((f'plain-{count}', f'fn pad() -> str {{ "{pad}" }}\npub fn main() -> u8 {{ 42 }}', 0))
    for bits in (1, 2, 3):
        body = 'let f: f64 = 1.5; if "$f" != "1.5" { return 1 }; ' if bits & 1 else ''
        if bits & 2:
            body += 'provide { ZoneSys } { if check_ts(0) == 0 { 42 } else { 2 } }'
        else:
            body += '42'
        cases.append((f'used-{bits}', (zone if bits & 2 else '') + 'pub fn main() -> u8 { '+body+' }', bits))
    with tempfile.TemporaryDirectory() as tmp:
        directory = Path(tmp)
        requests = []
        for name, source, _ in cases:
            file = directory/(name+'.blood')
            file.write_text(clone + source + '\n')
            requests.append(f'{directory/name}\t{file}\n')
        res = subprocess.run([args.gpu.resolve(), '--server'], input=''.join(requests),
                             capture_output=True, text=True, check=True, timeout=120)
        assert res.stdout.splitlines() == ['0']*len(cases), (res.stdout, res.stderr)
        bad = []
        for name, _, bits in cases:
            exe = directory/name
            image = exe.read_bytes()
            got = [image.count(b) for b in helpers]
            result = subprocess.run([exe], capture_output=True, env=dict(os.environ, TZ='UTC'), timeout=5)
            assert (result.returncode, result.stdout, result.stderr) == (42, b'', b''), (name, result)
            if got != [bits & 1, bits >> 1]:
                bad.append((name, got))
        assert not bad, bad
        print(f'clone helpers: {len(cases)} images and executions passed')


if __name__ == '__main__':
    main()
