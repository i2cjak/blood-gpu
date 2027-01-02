"""bench/gpu.sh check python3 tests/c_link.py --gpu build/blood-gpu [--blood-only]

The C code of a package (c_sources): programs in tests/c_link print the same as Blood's, dev and release. What Blood
refuses only when it links, a build refuses too, and --check accepts. C code that cannot be placed is refused by name.
Also examples/c-library of Blood.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V
sys.path.insert(0, str(V.ROOT / 'tools'))
import packages as P

HERE = V.ROOT / 'tests/c_link'
EXAMPLE = P.REF_BLOOD / 'examples/c-library'
STATS = (EXAMPLE / 'stats.c').read_text()
MAIN = (EXAMPLE / 'main.blood').read_text()


def manifest(name, files, more=''):
    listed = ', '.join(f'"{f}"' for f in files)
    return (f'Package {{\n    name: "{name}"\n    entry: "{name}.main"\n    ffi: Ffi {{\n        symbols: ["*"]\n'
            f'        // c_sources: ["not_this.c"]\n        common: Link {{ c_sources: [{listed}]{more} }}\n    }}\n}}\n')


def example(more_c='', files=None, sources=('stats.c',), more=''):
    texts = {'main.blood': MAIN, 'stats.c': STATS + more_c, 'package.blood': manifest('stats', sources, more)}
    for name, text in (files or {}).items():
        texts[name] = text
    return {k: v for k, v in texts.items() if v is not None}


def one(signature, call, c, before=''):
    return {'package.blood': manifest('app', ['a.c']), 'a.c': '#include <stdint.h>\n' + c, 'main.blood': f'''namespace app
extern service S {{ {signature} = "zz" }}
{before}
pub fn main() needs {{ std.sys.Stdio }} fails {{ std.sys.IoError }} {{
    provide {{ S }} {{ let got = {call}
        std.sys.Stdio.write_out("${{got}}\\n")? }}
}}
'''}


def many(kind, c_kind, n, value):
    names = [f'a{i}' for i in range(n)]
    total = ' + '.join(f'{x} * {i + 1}' for i, x in enumerate(names))
    return one(f'fn a({", ".join(f"{x}: {kind}" for x in names)}) -> {kind}', f'S.a({", ".join(value(i) for i in range(n))})',
               f'{c_kind} zz({", ".join(f"{c_kind} {x}" for x in names)}) {{ return {total}; }}\n')


def own(name):
    return {'package.blood': manifest(name, [name + '.c']), name + '.c': (HERE / (name + '.c')).read_text(),
            'main.blood': (HERE / (name + '.blood')).read_text()}


APPLY = 'int64_t zz(int64_t a, int64_t (*f)(int64_t)) { return f(a) * 2; }\n'
SAME = {
    'c-library': example(), 'calls': own('calls'), 'callbacks': own('callbacks'), 'trap': own('trap'),
    'two files and a header': example(files={'inc/k.h': '#define TWICE 2\n', 'more.c': '#include "k.h"\ndouble more(double a) { return a * TWICE * ONE; }\n',
                                             'stats.c': STATS.replace('total / (double)n', 'more(total) / (double)n').replace('double stats_mean', 'double more(double);\ndouble stats_mean')},
                                      sources=('stats.c', 'more.c'), more=', include_dirs: ["inc"], c_flags: ["-O1", "-DONE=1"]'),
    'six integers': many('i64', 'int64_t', 6, str), 'eight floats': many('f64', 'double', 8, lambda i: f'{i}.5'),
    'a name of libc': {k: v.replace('zz', 'getpid') for k, v in one('fn a(x: i64) -> i64', 'S.a(4)', 'int64_t zz(int64_t x) { return x + 1; }\n').items()},
}
# Blood refuses these when it links, and its check accepts them.
LINK = {
    'does not compile': example('int broken( {\n'), 'no such file': example(files={'stats.c': None}),
    'symbol missing': example(files={'stats.c': STATS.replace('stats_mean', 'stats_avg')}),
    'symbol twice': example(files={'more.c': '#include <stddef.h>\ndouble stats_mean(const double *x, size_t n) { return 1; }\n'}, sources=('stats.c', 'more.c')),
    'undefined in C': example('extern double nowhere(double); double stats_x(double a) { return nowhere(a); }\n'),
}
# Blood runs these. A build refuses them, with this word in the message. None: with our error at the C name.
GAPS = {
    'malloc': (example('#include <stdlib.h>\nvoid *stats_m(size_t n) { return malloc(n); }\n'), 'malloc'),
    'thread-local data': (example('_Thread_local int stats_t; int stats_g(void) { return ++stats_t; }\n'), 'stats_t'),
    'constructor': (example('static volatile int on; __attribute__((constructor)) static void up(void) { on = 1; } int stats_on(void) { return on; }\n'), 'constructors'),
    'seven integers': (many('i64', 'int64_t', 7, str), None), 'nine floats': (many('f64', 'double', 9, lambda i: f'{i}.5'), None),
    'closure': (one('fn a(x: i64, f: fn(i64) -> i64) -> i64', 'S.a(4, { x => x + 1 })', APPLY), None),
}

# Both refuse these in the check: a function for C holds no service, so it cannot call C again.
REFUSED = {
    'callback with a service': one('fn a(x: i64, f: fn(i64) -> i64) -> i64', 'S.a(4, again)', APPLY, 'fn again(x: i64) -> i64 needs { S } { x }'),
    'closure with a service': one('fn a(x: i64, f: fn(i64) -> i64) -> i64', 'S.a(4, { x => again(x) })', APPLY, 'fn again(x: i64) -> i64 needs { S } { x }'),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpu', type=Path, default=V.DEFAULT_GPU)
    parser.add_argument('--blood-only', action='store_true', help='only check that Blood answers as the lists say')
    args = parser.parse_args()
    cases = [(k, v, 'same', None) for k, v in SAME.items()] + [(k, v, 'link', None) for k, v in LINK.items()]
    cases += [(k, v, 'gap', word) for k, (v, word) in GAPS.items()]
    cases += [(k, v, 'refused', None) for k, v in REFUSED.items()]
    wrong = []
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        root = Path(tmp).resolve()

        def blood(i):
            folder = root / str(i)
            for name, text in cases[i][1].items():
                (folder / name).parent.mkdir(parents=True, exist_ok=True)
                (folder / name).write_text(text)
            got = [subprocess.run([str(V.CPU), '--db', 'db', *cmd], cwd=folder, capture_output=True, timeout=120)
                   for cmd in (['check'], ['run', '--dev'], ['run', '--release'])]
            return [(r.returncode, r.stdout, r.stderr) for r in got]

        with ThreadPoolExecutor(6) as pool:
            want = list(pool.map(blood, range(len(cases))))
        for (name, _, kind, _), (check, dev, release) in zip(cases, want):
            linked = b'native link failed' in dev[2] and b'native link failed' in release[2]
            if (check[0] != 0) != (kind == 'refused') or dev[:2] != release[:2] or linked != (kind == 'link'):
                wrong.append(f'Blood answers differently than listed: {name}: {check[0]} {dev} {release}'[:900])
        if not args.blood_only:
            server = P.start_server(args.gpu.resolve(), P.REF_BLOOD / 'std')
            for i, (name, files, kind, word) in enumerate(cases):
                folder = root / str(i)
                inputs = [folder / 'main.blood', folder / 'package.blood']
                rc, notes = P.run_req(server, '--check', inputs)
                if (rc != 0) != (kind == 'refused'):
                    wrong.append(f'--check: {name}: {rc} {notes[:2]}')
                out = folder / 'out'
                rc, notes = P.run_req(server, str(out), inputs)
                if kind == 'same':
                    if rc:
                        wrong.append(f'the build refuses: {name}: {notes[:2]}')
                        continue
                    ran = subprocess.run([str(out)], capture_output=True, timeout=30)
                    _, text, error = dev = want[i][1]
                    if ran.stdout != text or V.trap_category(ran.stderr) != V.trap_category(error) or (ran.returncode == 0) != (dev[0] == 0):
                        wrong.append(f'differs: {name}: {ran.returncode} {ran.stdout.decode()} {ran.stderr.decode()}\n  Blood: {dev[0]} {text.decode()}')
                    elif ran.returncode != dev[0]:
                        print(f'note: {name}: exit {ran.returncode}, Blood {dev[0]}')
                else:
                    text = ' '.join(map(str, notes))
                    if rc != 1 or out.exists() or (word and word not in text) or (kind == 'gap' and not word and 'unsupported' not in text):
                        wrong.append(f'the build should refuse: {name}: {rc} {notes[:3]}')
            # The C code of one request is gone in the next one.
            rc, notes = P.run_req(server, str(root / 'alone'), [root / '0/main.blood'])
            if rc != 1 or 'unsupported' not in ' '.join(map(str, notes)):
                wrong.append(f'the C code of the last request is still there: {rc} {notes[:2]}')
            server.stdin.close()
            server.wait()
    print('\n'.join(wrong) or f'{len(cases)} cases as expected')
    return bool(wrong)


if __name__ == '__main__':
    sys.exit(main())
