"""Structs and enums with more than 64 members: bench/gpu.sh check python3 tests/many_members.py --gpu build/blood-gpu
Every program goes to both modes of Blood and to the GPU compiler. They must agree on the verdict and on the exit code.
KNOWN names programs that Blood runs and this compiler refuses. Once one of them agrees, the test fails, so that it leaves the list."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V

KNOWN = set()


def names(n, f):
    return ', '.join(f(i) for i in range(n))


def arms(r):
    return ', '.join(f'.V{i} => {i % 199}' for i in r)


def programs():
    main = 'pub fn main() -> u8 {{ {} }}\n'.format
    for n in (17, 64, 65, 198, 256):
        plain = f'enum E {{ {names(n, "V{}".format)} }}\n'
        yield f'enum{n}', plain + f'fn f(e: E) -> u8 {{ match e {{ {arms(range(n))} }} }}\n' + main(f'if f(E.V3) != 3 || f(E.V{n-2}) != {(n-2)%199} {{ return 250 }}; f(E.V{n-1})')
        fields, all_ = names(n, 'f{}: u64'.format), names(n, lambda i: f'f{i}: {i}')
        yield f'struct{n}', f'struct S {{ {fields} }}\n' + main(f'let s = S {{ {all_} }}; if s.f{n-2} != {n-2} {{ return 250 }}; (s.f{n-1} % 251).to_u8()')
        turned = ', '.join(f'f{i}: {i}' for i in reversed(range(n)))
        yield f'turned{n}', f'struct S {{ {fields} }}\n' + main(f'let s = S {{ {turned} }}; if s.f1 != 1 {{ return 250 }}; (s.f{n-1} % 251).to_u8()')
        yield f'defaults{n}', f'struct S {{ {names(n, lambda i: f"f{i}: u64 = {i}")} }}\n' + main(f'let s = S {{ f2: 9 }}; if s.f2 != 9 {{ return 250 }}; (s.f{n-1} % 251).to_u8()')
        yield f'missing{n}', plain + f'fn f(e: E) -> u8 {{ match e {{ {arms(range(n-1))} }} }}\n' + main('f(E.V3)')
        yield f'same_field{n}', f'struct S {{ {fields}, f{n//2}: u64 }}\n' + main('0')
        yield f'same_variant{n}', f'enum E {{ {names(n, "V{}".format)}, V{n-1} }}\n' + main('0')
    n = 70
    plain = f'enum E {{ {names(n, "V{}".format)} }}\n'
    f = lambda a: plain + f'fn f(e: E) -> u8 {{ match e {{ {a} }} }}\n'
    yield 'missing_66', f(arms(i for i in range(n) if i != 66)) + main('f(E.V3)')
    yield 'missing_2', f(arms(i for i in range(n) if i != 2)) + main('f(E.V3)')
    yield 'twice_68', f(arms([*range(n), 68])) + main('f(E.V3)')
    yield 'rest', f(arms(range(60, 70)) + ', _ => 7') + main('f(E.V68) + f(E.V4)')
    yield 'after_rest', f(arms(range(60)) + ', _ => 7, .V66 => 1') + main('f(E.V68)')
    yield 'either', f(' | '.join(f'.V{i}' for i in range(0, n, 2)) + ' => 1, ' + ' | '.join(f'.V{i}' for i in range(1, n, 2)) + ' => 2') + main('f(E.V68) * 10 + f(E.V69)')
    yield 'either_missing', f(' | '.join(f'.V{i}' for i in range(0, n, 2)) + ' => 1, ' + ' | '.join(f'.V{i}' for i in range(1, n-2, 2)) + ' => 2') + main('f(E.V68)')
    yield 'guard', plain + f'fn f(e: E, g: bool) -> u8 {{ match e {{ _ if g => 200, {arms(range(n))} }} }}\n' + main('f(E.V68, true) + f(E.V3, false)')
    yield 'guard_one', plain + f'fn f(e: E, g: bool) -> u8 {{ match e {{ .V66 if g => 200, {arms(range(n))} }} }}\n' + main('f(E.V66, true) + f(E.V3, false)')
    yield 'guard_only', plain + f'fn f(e: E, g: bool) -> u8 {{ match e {{ {arms(range(n-1))}, .V69 if g => 2 }} }}\n' + main('f(E.V66, true)')
    # Text of a variant needs std, see tests/with_std/show_many_variants.blood.
    yield 'derived', '@derive(Copy, Eq, Ord)\n' + plain + main('let a = E.V68; let b = E.V4; let n = 0; if a == b { n += 1 }; if b < a { n += 2 }; if a > b { n += 4 }; n')
    load = f'enum E {{ {names(n, lambda i: f"V{i}(u64)" if i % 3 else f"V{i}")} }}\n'
    each = [f'.V{i}(x) => x + {i}' if i % 3 else f'.V{i} => {i}' for i in range(n)]
    def g(a):
        return load + f'fn f(e: E) -> u64 {{ match e {{ {", ".join(a)} }} }}\n'
    yield 'payload', g(each) + main('(f(E.V68(5)) + f(E.V69) + f(E.V1(2))).to_u8()')
    yield 'deep', g([*each[:67], '.V67(0) => 1', '.V67(x) => x', *each[68:]]) + main('(f(E.V67(9)) * 10 + f(E.V67(0))).to_u8()')
    yield 'deep_missing', g([*each[:67], '.V67(0) => 1', *each[68:]]) + main('f(E.V67(9)).to_u8()')
    yield 'deep_unreachable', g([*each[:67], '.V67(x) => x', '.V67(0) => 1', *each[68:]]) + main('f(E.V67(9)).to_u8()')
    # 16 of 242 variants are tested two levels deeper: the shape of the largest match in Blood's own compiler.
    wide = 'enum K { A, B, C }\nenum Op { ' + names(242, 'V{} {{ a: K, b: Option<u64>, c: bool }}'.format) + ' }\n'
    def h(hard, skip=None, extra=''):
        a = []
        for i in range(242):
            if i in hard:
                a += [p for k, p in enumerate((f'.V{i} {{ a: .A, .. }} => 1', f'.V{i} {{ a: .B, b: .Some(_), .. }} => 42', f'.V{i} {{ a: .B, b: .None, .. }} => 3', f'.V{i} {{ a: .C, c: true, .. }} => 4', f'.V{i} {{ a: .C, c: false, .. }} => 5')) if (i, k) != skip]
            else:
                a.append(f'.V{i} {{ .. }} => {i % 40}')
        return wide + 'fn f(v: Op) -> u8 { match v {\n' + ',\n'.join(a) + extra + ' } }\n'
    value = 'f(Op.V{} {{ a: .B, b: .Some(1), c: true }})'.format
    last, spread = range(226, 242), range(1, 242, 16)
    yield 'deep16_last', h(last) + main(value(241) + ' + ' + value(7))
    yield 'deep16_spread', h(spread) + main(value(225) + ' + ' + value(7))
    yield 'deep16_missing', h(spread, (225, 2)) + main(value(225))
    yield 'deep16_unreachable', h(spread, None, ', .V225 { a: .C, .. } => 9') + main(value(225))
    yield 'deep60', h(range(0, 240, 4)) + main(value(236) + ' + ' + value(7))
    n = 130
    fields = names(n, 'f{}: u64'.format)
    all_ = names(n, lambda i: f'f{i}: {i}')
    s = f'struct S {{ {fields} }}\n'
    make = f'let s = S {{ {all_} }}; '
    yield 'field_twice', s + main(f'let s = S {{ {all_}, f128: 1 }}; 0')
    yield 'field_missing', s + main('let s = S { ' + all_.replace(', f127: 127', '') + ' }; 0')
    yield 'field_unknown', s + main(f'let s = S {{ {all_.replace("f127", "f999")} }}; 0')
    yield 'base', s + main(make + 'let t = S { f128: 9, f1: 2, ..s }; (t.f128 + t.f1 + t.f129).to_u8()')
    yield 'write', s + main('let s = S { ' + all_ + ' }; s.f128 = 7; s.f64 += 2; (s.f128 + s.f64 + s.f0).to_u8()')
    yield 'take_apart', s + main(make + 'let S { f129, f64: x, f3, .. } = s; (f129 + x + f3).to_u8()')
    yield 'pattern', s + main(make + 'match s { S { f128: 1, .. } => 1, S { f128: 128, f63: 63, f1, .. } => f1.to_u8() + 5, _ => 2 }')
    yield 'pattern_twice', s + main(make + 'match s { S { f128: 1, f128: 2, .. } => 1, _ => 2 }')
    for i, j in ((61, 62), (62, 63), (63, 64), (123, 124), (124, 125), (1, 129)):
        flags = f'struct B {{ {names(n, "f{}: bool".format)} }}\n'
        pairs = ', '.join(f'B {{ f{i}: {a}, f{j}: {b}, .. }} => {k}' for k, (a, b) in enumerate((('true', 'true'), ('true', 'false'), ('false', 'true'), ('false', 'false'))))
        b = f'let b = B {{ {names(n, lambda q: f"f{q}: {str(q == i).lower()}")} }}; '
        yield f'places{i}_{j}', flags + main(b + f'match b {{ {pairs} }}')
        yield f'places{i}_{j}_missing', flags + main(b + f'match b {{ {pairs.rsplit(", B", 1)[0]} }}')
    yield 'equal', '@derive(Eq)\n' + s + main(make + f'let t = S {{ {all_} }}; if s == t {{ 3 }} else {{ 4 }}')
    yield 'owned', f'struct Q {{ {names(69, "f{}: u64".format)}, v: Option<[u64; 2]>, l: str }}\n' + main('let q = Q { ' + names(69, lambda i: f'f{i}: {i}') + ', v: .Some([4, 5]), l: "abc" }; let n = match q.v { .Some(a) => a[1], .None => 0 }; (n + q.l.len + q.f68).to_u8()')
    # The types of fields 61 and 65 name a view, those beside them do not.
    parts = names(70, lambda i: f'f{i}: view str' if i in (61, 65) else f'f{i}: [u64; 2]' if i in (62, 66) else f'f{i}: u64')
    for i in (59, 61, 62, 65, 66):
        built = names(70, lambda q: f'f{q}: "ab"' if q in (61, 65) else f'f{q}: [3, 4]' if q in (62, 66) else f'f{q}: {q}')
        kind = 'str' if i in (61, 65) else 'u64' if i == 59 else '[u64; 2]'
        use = {'str': 'x.len', 'u64': 'x', '[u64; 2]': 'x[1]'}[kind]
        yield f'view{i}', f'struct W {{ {parts} }}\nfn get(w: W) -> {"view str" if kind == "str" else kind} {{ w.f{i} }}\n' + main(f'let w = W {{ {built} }}; let x = get(w); {use}.to_u8()')
        yield f'view{i}_owned', f'struct W {{ {parts} }}\nfn get(w: W) -> {kind} {{ w.f{i} }}\n' + main(f'let w = W {{ {built} }}; let x = get(w); {use}.to_u8()')
    for p in (3, 62, 63, 64, 129):
        t = 'namespace a\npub struct S { ' + names(n, lambda i: ('priv ' if i == p else '') + f'f{i}: u64') + f' }}\npub fn mk() -> a.S {{ a.S {{ {all_} }} }}\nnamespace b\n'
        yield f'priv{p}', t + main(f'let s = a.mk(); s.f{p} = 1; s.f4.to_u8()')
        yield f'priv{p}_read', t + main(f'let s = a.mk(); s.f{p}.to_u8()')
        yield f'priv{p}_other', t + main('let s = a.mk(); s.f65 = 1; (s.f65 + s.f4).to_u8()')
        for kind, v in (('variant', f'priv V{p}'), ('payload', f'V{p} {{ priv x: u64 }}'), ('open', f'V{p} {{ x: u64 }}')):
            e = 'namespace a\npub enum E { ' + names(n, lambda i: v if i == p else f'V{i}') + ' }\npub fn mk() -> a.E { a.E.V4 }\nnamespace b\n'
            yield f'{kind}{p}', e + main(f'match a.mk() {{ .V{p}{"" if kind == "variant" else " { .. }"} => 1, _ => 2 }}')
            yield f'{kind}{p}_other', e + main('match a.mk() { .V65 { .. } => 1, .V4 => 3, _ => 2 }' if p == 65 else 'match a.mk() { .V65 => 1, .V4 => 3, _ => 2 }')
    errors = f'enum F {{ {names(n, "V{}".format)} }}\nstruct G {{ n: u8 }}\nfn go(i: u64) -> u8 fails {{ F, G }} {{ if i == 0 {{ fail F.V128 }}; if i == 1 {{ fail G {{ n: 9 }} }}; 1 }}\n'
    caught = names(n, lambda i: f'F.V{i} => {i}')
    yield 'catch', errors + main(f'(go(0) catch {{ {caught}, G {{ n }} => n }}) + (go(1) catch {{ {caught}, G {{ n }} => n }})')
    yield 'catch_missing', errors + main('go(0) catch { ' + caught.replace(', F.V127 => 127', '') + ', G { n } => n }')
    yield 'catch_rest', errors + main('go(0) catch { F.V127 => 1, F.V128 => 2, _ => 3 }')
    nest = names(n, lambda i: f'.V{i} => {"match e { " + arms(range(n)) + " }" if i in (3, 128) else i % 199}')
    yield 'nested', f'enum E {{ {names(n, "V{}".format)} }}\nfn f(e: E) -> u8 {{ match e {{ {nest} }} }}\n' + main('f(E.V128)')
    yield 'inside_option', f'enum E {{ {names(n, "V{}".format)} }}\nfn f(e: Option<E>) -> u8 {{ match e {{ {names(n, lambda i: f".Some(.V{i}) => {i}")}, .None => 200 }} }}\n' + main('f(.Some(E.V128))')


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--gpu', type=Path)
    p.add_argument('--only', default='')
    a = p.parse_args()
    todo = [(n, s) for n, s in programs() if a.only in n]
    def show(r):
        return 'refused' if r is None else f'exit {r}'
    with tempfile.TemporaryDirectory(dir=Path(__file__).resolve().parents[1] / 'build') as t:
        folders = {n: Path(t).resolve() / n for n, _ in todo}
        files = {n: V.package(folders[n], {'main.blood': s.encode()}) for n, s in todo}
        text = {}
        def blood(job):
            n, mode = job
            r = subprocess.run(V.oracle(db=f'store_{mode}', mode=mode), cwd=folders[n], capture_output=True, text=True, timeout=600)
            text[n, mode] = ' '.join((r.stdout + r.stderr).split())[:150]
            return None if r.returncode else subprocess.run([folders[n] / f'cpu_{mode}'], capture_output=True, timeout=30).returncode
        jobs = [(n, m) for n, _ in todo for m in ('dev', 'release')]
        with ThreadPoolExecutor(8) as pool:
            want = dict(zip(jobs, pool.map(blood, jobs)))
        got = {}
        if a.gpu:
            with V.server_process(a.gpu.resolve()) as server:
                for n, _ in todo:
                    code, why = V.resident_detail(server, files[n])
                    text[n, 'gpu'] = ' '.join(why.split())[:150]
                    got[n] = None if code else subprocess.run([folders[n] / 'gpu'], capture_output=True, timeout=30).returncode
        bad = known = 0
        for n, _ in todo:
            dev, release = want[n, 'dev'], want[n, 'release']
            if not a.gpu:
                print(f'{n:22} {show(dev)}', '' if dev == release else f'RELEASE {show(release)}', text[n, 'dev'] if dev is None else '')
            elif n in KNOWN and got[n] is None and dev == release and dev is not None:
                known += 1
                print(f'KNOWN {n}: Blood {show(dev)}, GPU refused', text[n, 'gpu'])
            elif n in KNOWN and dev == release == got[n]:
                bad += 1
                print(f'FAIL {n}: agrees now; take it out of KNOWN')
            elif not dev == release == got[n]:
                bad += 1
                print(f'FAIL {n}: Blood {show(dev)} / {show(release)}, GPU {show(got[n])}', text[n, 'gpu'] if got[n] is None else text[n, 'dev'])
        if a.gpu:
            print(f'many_members: {len(todo) - bad - known}/{len(todo)} agree, {known} known to be refused')
        return bad != 0


if __name__ == '__main__':
    sys.exit(main())
