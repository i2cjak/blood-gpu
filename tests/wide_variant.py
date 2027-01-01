"""Run bench/gpu.sh check python3 tests/wide_variant.py --gpu build/blood-gpu."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V


def named(n, ty='u8'):
    return ', '.join(f'f{i}: {ty}' for i in range(1, n+1))


def values(n):
    return ', '.join(f'f{i}: {i}u8' for i in range(n, 0, -1))


def ownership():
    for n in (17,33):
        fields = ', '.join(f'f{i}: u8' for i in range(2,n))
        init = ', '.join(f'f{i}: 0' for i in range(2,n))
        head = f'''struct Bag {{ a: [u8; 2] }}
enum E {{ A {{ first: Bag, {fields}, last: Bag }}, B }}
fn take(move b: Bag) -> u8 {{ b.a[0] }}
fn bump(mut b: Bag) {{ b.a[0] += 1 }}
pub fn main() -> u8 {{
    let e = E.A {{ last: Bag {{ a: [40, 4] }}, {init}, first: Bag {{ a: [2, 6] }} }}
'''
        for label, expr in [
            ('move','let x = take(move last); x + first.a[0]'),
            ('reuse','let x = take(move last); x + last.a[0]'),
            ('mut','bump(mut last); last.a[0] + 1'),
            ('mut_after','bump(mut last); let x = take(move last); bump(mut last); x'),
            ('view','let v = last.a[..]; last.a[0] = 0; v[0] + 2'),
            ('view_mut','let v = last.a[..]; bump(mut last); v[0] + 2'),
            ('view_other','let v = last.a[..]; bump(mut first); v[0] + first.a[0] - 1'),
        ]:
            yield f'{label}{n}',head+'    match move e { .A { last, first, .. } => { '+expr+' }, _ => 1 }\n}\n'
    for kind in ('fail','return','normal'):
        fields = ', '.join(f'f{i}: u8' for i in range(2,17))
        init = ', '.join(f'f{i}: 0' for i in range(2,16))
        middle = {'fail':'stop(mut trace)?','return':'{ mark(mut trace, 2); if trace == 12 { return 7u8 }; 0u8 }','normal':'step(mut trace, 2)'}[kind]
        final = 1234 if kind=='normal' else 124
        yield 'order_'+kind, f'''struct Bag {{ a: u8 }}
struct Err {{ n: u8 }}
enum E {{ A {{ last: u8, {fields}, first: Bag }} }}
fn mark(mut t: u64, d: u64) {{ t = 10 * t + d }}
fn step(mut t: u64, d: u64) -> u8 {{ mark(mut t, d); 7u8 }}
fn stop(mut t: u64) -> u8 fails {{ Err }} {{ mark(mut t, 2); fail Err {{ n: 7 }} }}
fn work(mut trace: u64) -> u8 fails {{ Err }} {{
    defer mark(mut trace, 4)
    let b = Bag {{ a: 7u8 }}
    let e = E.A {{ first: {{ mark(mut trace, 1); move b }}, {init}, f16: {middle}, last: step(mut trace, 3) }}
    match e {{ .A {{ first, .. }} => first.a }}
}}
pub fn main() -> u8 {{
    let trace = 0u64
    let x = try {{ work(mut trace)? }} catch {{ Err {{ n }} => n }}
    if trace == {final} && x == 7 {{ 42 }} else {{ 1 }}
}}
'''


def extra():
    for n in (16,17,20,64,65):
        decl=f'enum E {{ A {{ {named(n)} }}, B {{ {named(n)} }} }}'
        build=f'let e = E.B {{ {values(n)} }}'
        for op,body in [
            ('is',f'if e is .B {{ f{n}: {n}, .. }} {{ 42 }} else {{ 0 }}'),
            ('or',f'match e {{ .A {{ f{n}: x, .. }} | .B {{ f{n}: x, .. }} => if x == {n} {{ 42 }} else {{ 0 }} }}'),
            ('full','match e { .B { '+', '.join(f'f{i}' for i in range(n,0,-1))+' } => if f1 == 1 && f'+str(n)+' == '+str(n)+' { 42 } else { 1 }, _ => 2 }'),
            ('clone',f'let c = e.clone()\n match c {{ .B {{ f{n}, .. }} => if f{n} == {n} {{ 42 }} else {{ 1 }}, _ => 2 }}'),
        ]:
            yield op+str(n),decl+'\npub fn main() -> u8 { '+build+'\n '+body+' }'
        yield 'defaults'+str(n),f'''enum D {{ A {{ {named(n)} }}, B {{ {named(n-1)}, last: u8 = 42 }} }}
pub fn main() -> u8 {{ let e = D.B {{ {values(n-1)} }}
 match e {{ .B {{ last, .. }} => last, _ => 0 }} }}'''
        yield 'nested'+str(n),f'''enum Outer {{ Wrap(E) }}
{decl}
pub fn main() -> u8 {{ {build}
 let v = Outer.Wrap(e)
 match v {{ .Wrap(.B {{ f{n}: x, .. }}) => if x == {n} {{ 42 }} else {{ 0 }}, _ => 1 }} }}'''


def cases():
    for name, source in ownership():
        valid = not name.startswith(('reuse', 'mut_after', 'view1', 'view3', 'view_mut'))
        yield name, source, valid, valid
    for name, source in extra():
        yield name, source, True, not name.endswith('65')
    variants = ',\n'.join(f'    V{i} {{ {named(64)} }}' for i in range(64))
    yield 'many', 'enum Many {\n'+variants+'\n}\npub fn main() -> u8 { 42 }\n', True, True
    for n in (16, 17, 20, 21, 32, 33, 63, 64, 65):
        decl = f'enum E<T> {{ A {{ {named(n, "T")} }}, B }}'
        body = f'''let v: E<u8> = .A {{ {values(n)} }}
    match v {{ .A {{ f{n}: high, f1: low, .. }} => if high == {n} && low == 1 {{ 42 }} else {{ 2 }}, _ => 1 }}'''
        yield f'named{n}', f'{decl}\npub fn main() -> u8 {{ {body} }}', True, n <= 64
        fields = ', '.join(['u8']*n)
        args = ', '.join(f'{i}u8' for i in range(n))
        binds = ', '.join(f'x{i}' for i in range(n))
        yield f'pos{n}', f'''enum E {{ A({fields}), B }}
pub fn main() -> u8 {{
    let x = E.A({args})
    match x {{ .A({binds}) => if x{n-1} == {n-1} {{ 42 }} else {{ 1 }}, _ => 2 }}
}}''', True, n <= 64
    yield 'mixed', f'''enum E {{ A {{ {named(16)} }}, B {{ {named(17)} }} }}
pub fn main() -> u8 {{
    let a = E.A {{ {values(16)} }}
    let b = E.B {{ {values(17)} }}
    let x: u8 = match a {{ .A {{ f16, .. }} => f16, _ => 0 }}
    match b {{ .B {{ f17, f9, .. }} => x + f17 + f9, _ => 0 }}
}}''', True, True
    # Last single-digit slot and both escaped slots, at two depths.
    for slot in (62, 63, 64):
        for nested in (False, True):
            for complete in (False, True):
                def arm(value):
                    pat = f'.A {{ f{slot}: {value}, .. }}'
                    return f'.Wrap({pat})' if nested else pat
                decl = f'enum E {{ A {{ {named(64, "bool")} }} }}'
                if nested:
                    decl += '\nenum Outer { Wrap(E) }'
                arg = 'Outer' if nested else 'E'
                other = f', {arm("false")} => 1' if complete else ''
                fields = ', '.join(f'f{i}: {str(i == slot).lower()}' for i in range(1, 65))
                value = 'E.A { '+fields+' }'
                if nested:
                    value = f'Outer.Wrap({value})'
                yield f'cover{slot}_{nested}_{complete}', f'''{decl}
fn probe(e: {arg}) -> u8 {{ match e {{ {arm("true")} => 42{other} }} }}
pub fn main() -> u8 {{ probe({value}) }}''', complete, complete


def oracle(job):
    name, folder, valid, _ = job
    for mode in ('dev', 'release'):
        p = V.run(V.oracle(mode=mode), folder, False)
        if valid:
            assert p.returncode == 0, (name, mode, p.stderr[:500])
            assert V.observe(folder/('cpu_'+mode)) == (42, b'', b''), (name, mode)
        else:
            assert p.returncode == 1 and b'rejected' in p.stderr+p.stdout, (name, mode, p.stderr[:500])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--gpu')
    args = ap.parse_args()
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        jobs = []
        for name, src, valid, accepted in cases():
            folder = Path(tmp)/name
            V.package(folder, {'main.blood': src.encode()})
            jobs.append((name, folder, valid, accepted))
        with ThreadPoolExecutor(3) as pool:
            list(pool.map(oracle, jobs))
        print(len(jobs), 'Blood dev and release cases passed')
        if not args.gpu:
            return
        for opts in ([], ['--std', V.library()]):
            requests = jobs
            paths = [folder/f'gpu{i}' for i, (_, folder, _, _) in enumerate(requests)]
            data = ''.join(f'{out}\t{folder}/main.blood\n' for out, (_, folder, _, _) in zip(paths, requests))
            p = subprocess.run([args.gpu, *opts, '--server'], input=data, text=True,
                               capture_output=True, timeout=90, check=True)
            bad = []
            for job, out, code in zip(requests, paths, p.stdout.splitlines(), strict=True):
                if code != ('0' if job[3] else '1') or (code == '0' and V.observe(out) != (42, b'', b'')):
                    bad.append(job[0])
            assert not bad, (bad, p.stderr[:1200])
            print(opts, len(requests), 'passed')


if __name__ == '__main__':
    main()
