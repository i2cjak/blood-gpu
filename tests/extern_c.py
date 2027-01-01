"""bench/gpu.sh check python3 tests/extern_c.py --gpu build/blood-gpu

Operations of extern services whose C functions nothing here links. --check agrees with Blood's check
on each signature of extern_c.txt and on each function given to C, and a build refuses the symbol.
Also examples/c-library of Blood, and programs that use execvpe and ptrace, which a build knows.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V
sys.path.insert(0, str(V.ROOT / 'tools'))
import packages as P

# Blood accepts these. What we refuse for now: a generic function given to C, vectors, a linear handle.
GAPS = {'fn a(x: [simd<f32, 4>]) = "zz_a"', 'fn a(x: LinH) = "zz_a"',
        'f: fn(f64, mut Above), mut c: Above | fn cb<T>(x: T, mut a: Above) { } | cb, mut c'}


def split(text):
    out, depth = [''], 0
    for i, c in enumerate(text):
        depth += (c in '([{<') - (c in ')]}' or c == '>' and text[i - 1] != '-')
        if c == ',' and not depth:
            out.append('')
        else:
            out[-1] += c
    return [x.strip() for x in out if x.strip()]


def called(types, op):
    """A program in which a function passes its own parameters on to the operation."""
    start = end = op.index('(')
    depth = 0
    for end in range(start, len(op)):
        depth += (op[end] == '(') - (op[end] == ')')
        if not depth:
            break
    row = re.search(r'fails \{.*?\}', op[end:])
    params = [re.sub(r'^(\.\.\.)?(@ptr )?', '', p) for p in split(op[start + 1:end])]
    args = ', '.join(re.match(r'((?:mut |move )?\w+)', p)[1] for p in params)
    return (f'{types}extern service S {{\n    {op}\n}}\nfn go({", ".join(params)}) needs {{ S }} {row[0] if row else ""} '
            f'{{ let _ = S.a({args}){"?" if row else ""} }}\npub fn main() {{}}\n')


def given(types, line):
    params, functions, args, *before = [x.strip() for x in line.split(' | ')]
    return f'''{types}extern service S {{
    fn a({params}) = "zz_a"
}}
{functions}
fn go() needs {{ S }} {{
    let c = Above {{ limit: 1.0, count: 0 }}
    let c2 = Above {{ limit: 1.0, count: 0 }}
    let p = Plain {{ a: 1 }}
    let o = Own {{ a: 1 }}
    let n: u64 = 3
    let b: [u8; 2] = [1, 2]
    {before[0] if before else ''}
    S.a({args})
}}
pub fn main() {{ provide {{ S }} {{ go() }} }}
'''


# name: (functions, operation). What @c_symbol may name, and with which type.
GIVE = '@c_fn("zz_g") pub fn g(x: u64) -> u64 { x + 1 }'
TAKE = '@c_symbol("zz_g")\n    fn a() -> std.ffi.CFn<fn(u64) -> u64>'
SYMBOLS = {
    'ours': (GIVE, TAKE), 'priv operation': (GIVE, TAKE.replace('fn a', 'priv fn a')), 'foreign': ('', TAKE),
    'semicolon': (GIVE, TAKE + ';'), 'other signature': (GIVE, TAKE.replace('(u64) -> u64', '(i32)')),
    'u64 result': (GIVE, TAKE.replace('std.ffi.CFn<fn(u64) -> u64>', 'u64')),
    'handle result': (GIVE, TAKE.replace('std.ffi.CFn<fn(u64) -> u64>', 'H')),
    'option': (GIVE, TAKE.replace('std.ffi.CFn<fn(u64) -> u64>', 'Option<std.ffi.CFn<fn(u64) -> u64>>')),
    'data': ('', TAKE.replace('std.ffi.CFn<fn(u64) -> u64>', 'std.ffi.Ptr<u8>')),
    'unit': (GIVE, TAKE.replace(' -> std.ffi.CFn<fn(u64) -> u64>', '')),
    'signal': ('@c_fn("zz_g", signal_safe: true) pub fn g(x: i32) { }', TAKE.replace('(u64) -> u64', '(i32)')),
    'priv function': (GIVE.replace('pub ', ''), TAKE), 'record': ('@c_fn("zz_g") pub fn g(x: Above) { }', TAKE.replace('(u64) -> u64', '(Above)')),
    'function fails': ('@c_fn("zz_g") pub fn g(x: u64) -> u64 fails { Errno } { x }', TAKE),
}
# These link in Blood too, and run here.
LINKED = {'ours', 'priv operation', 'semicolon', 'signal', 'priv function'}


def symbol(types, functions, op):
    return (f'{types}{functions}\nextern service S {{\n    {op}\n}}\n'
            'pub fn main() -> u8 { provide { S } { let _ = S.a(); 42 } }\n')


EXEC = r'''
@repr(C) struct Status { word: i32 }
extern service C {
    fn fork() -> i32 = "fork"
    fn waitpid(pid: i32, mut status: Status, options: i32) -> i32 = "waitpid"
    fn execvpe(path: std.ffi.CStr, @ptr argv: [u64], @ptr envp: [u64]) -> i32 = "execvpe"
    fn ptrace(req: i32, ...pid: i32, addr: u64, data: u64) -> i64 = "ptrace"
    fn raise(n: i32) -> i32 = "raise"
    fn leave(code: i32) = "_exit"
}
fn run(path: std.ffi.CStr, args: [u64], env: [u64]) -> i32 needs { C } {
    let s = Status { word: 0 }
    let pid = C.fork()
    if pid == 0 {
        let _ = C.execvpe(path, args, env)
        C.leave(99)
    }
    if C.waitpid(pid, mut s, 0) != pid { return -1 }
    s.word >> 8
}
fn traced(at: u64) -> i32 needs { C } {
    let s = Status { word: 0 }
    let pid = C.fork()
    if pid == 0 {
        if C.ptrace(0, 0, 0, 0) != 0 { C.leave(98) }
        let _ = C.raise(19)
        C.leave(7)
    }
    if C.waitpid(pid, mut s, 0) != pid || s.word & 255 != 127 { return 1 }
    let text = C.ptrace(1, pid, at, 0)
    if text & 0xffffff != 0x6f7774 { return 2 }
    if C.ptrace(2, pid, 8, 0) != -1 { return 3 }
    if C.ptrace(4, pid, at, 0x41) != 0 || C.ptrace(2, pid, at, 0) != 0x41 { return 4 }
    if C.ptrace(7, pid, 0, 0) != 0 { return 5 }
    if C.waitpid(pid, mut s, 0) != pid || s.word >> 8 != 7 { return 6 }
    if C.ptrace(7, pid, 0, 0) != -1 { return 7 }
    0
}
@c_fn("zz_next") pub fn next(x: u64) -> u64 { let v: Vec<u64> = [x, 1]; v[0] + v[1] }
@c_fn("zz_signal", signal_safe: true) pub fn on_signal(_n: i32) { }
extern service F {
    @c_symbol("zz_next")
    fn next_fn() -> std.ffi.CFn<fn(u64) -> u64>
    @c_symbol("zz_signal")
    fn signal_fn() -> std.ffi.CFn<fn(i32)>
    fn signal(n: i32, to: u64) -> u64 = "signal"
    fn me() -> u64 = "pthread_self"
}
fn handlers() -> bool needs { C, F } {
    let on = std.ffi.CFn.raw(F.signal_fn())
    if on == 0 || std.ffi.CFn.raw(F.next_fn()) == on || F.me() == 0 || F.me() != F.me() { return false }
    if F.signal(10, on) != 0 || C.raise(10) != 0 || C.raise(10) != 0 { return false }
    F.signal(10, 0) == on
}
pub fn main() -> u8 {
    provide { C, F } {
        if !handlers() { return 9 }
        let sh = c"sh"; let dash = c"-c"; let exit = c"exit $$N"; let n = c"N=5"
        let args: [u64; 4] = [sh.as_ptr(), dash.as_ptr(), exit.as_ptr(), 0]
        let env: [u64; 2] = [n.as_ptr(), 0]
        if run(sh, args, env) != 5 { return 1 }
        if run(c"/bin/sh", args, env) != 5 { return 2 }
        if run(c"no-such-program", args, env) != 99 { return 3 }
        if run(c"./script", args, env) != 5 { return 4 }
        let word = c"two words"
        traced(word.as_ptr()).to_u8() + 42
    }
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpu', type=Path, default=V.DEFAULT_GPU)
    gpu = parser.parse_args().gpu.resolve()
    types, ops, callbacks = (V.ROOT / 'tests/extern_c.txt').read_text().split('---\n')
    types = types.split('\n', 1)[1]
    cases = [(x, called(types, x)) for x in ops.splitlines()] + [(x, given(types, x)) for x in callbacks.splitlines()]
    cases += [('@c_symbol: ' + x, symbol(types, *pair)) for x, pair in SYMBOLS.items()]
    wrong = []
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        root = Path(tmp)

        def blood(i):
            folder = root / str(i)
            folder.mkdir()
            (folder / 'package.blood').write_text('Package { name: "app", entry: "app.main", ffi: Ffi { symbols: ["zz_*"] } }\n')
            (folder / 'main.blood').write_text('namespace app\n' + cases[i][1])
            run = V.run([str(V.CPU), '--db', 'db', 'check'], folder, False)
            return run.returncode == 0

        with ThreadPoolExecutor(6) as pool:
            want = list(pool.map(blood, range(len(cases))))
        assert 150 < sum(want) < len(want) - 100, 'the cases have to cover both answers'
        server = P.start_server(gpu, P.REF_BLOOD / 'std')
        for i, (name, _) in enumerate(cases):
            file = root / str(i) / 'main.blood'
            rc, notes = P.run_req(server, '--check', [file])
            if (rc == 0) != (want[i] and name not in GAPS):
                wrong.append(f'{"Blood accepts" if want[i] else "Blood refuses"}: {name}: {notes[:1]}')
            if name.startswith('@c_symbol: '):
                out = root / f'out{i}'
                rc, notes = P.run_req(server, str(out), [file])
                runs = rc == 0 and subprocess.run([str(out)], timeout=20).returncode == 42
                if runs != (name[11:] in LINKED) or (rc == 0) != runs:
                    wrong.append(f'the build: {name}: {rc} {notes[:1]}')
            elif want[i]: # no stub may ever stand in for a C function
                rc, notes = P.run_req(server, str(root / 'out'), [file])
                at = re.search(r'at byte (\d+)', ' '.join(notes))
                assert rc and not (root / 'out').exists(), name
                if name not in GAPS and (not at or int(at[1]) != file.read_bytes().index(b'zz_a"' if b'"zz_a"' in file.read_bytes() else b'yy_a"')):
                    wrong.append(f'the build refuses it elsewhere: {name}: {notes[:1]}')
        files = sorted((P.REF_BLOOD / 'examples/c-library').glob('main.blood'))
        for out in ('--check', str(root / 'out')):
            rc, notes = P.run_req(server, out, files)
            at = re.search(r'at byte (\d+)', ' '.join(notes))
            good = rc == 0 if out == '--check' else rc and at and int(at[1]) == files[0].read_bytes().index(b'stats_mean"')
            if not good:
                wrong.append(f'c-library {out}: {notes}')
        folder = root / 'exec'
        files = V.package(folder, {'main.blood': EXEC.encode()})
        (folder / 'script').write_text('exit $N\n')
        (folder / 'script').chmod(0o755)
        built = V.run(V.oracle(), folder, False)
        assert built.returncode == 0, built.stderr
        rc, notes = P.run_req(server, str(folder / 'ours'), files)
        server.stdin.close()
        result = [subprocess.run([str(x)], cwd=folder, capture_output=True, timeout=20) for x in [folder / 'cpu_dev'] + [folder / 'ours'] * (rc == 0)]
        codes = [x.returncode for x in result]
        if codes != [42, 42]:
            wrong.append(f'execvpe and ptrace: {codes} {notes}')
    print(*wrong, sep='\n')
    print(f'{len(cases) + 2 - len(wrong)} of {len(cases) + 2} agree, Blood accepts {sum(want)}')
    return bool(wrong)


if __name__ == '__main__':
    sys.exit(main())
