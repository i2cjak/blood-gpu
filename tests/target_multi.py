"""bench/gpu.sh check python3 tests/target_multi.py

Application extern services. Compare Linux eligibility with Blood check and
both builds. A missing Linux binding is still refused eagerly by this backend.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V

LINUX = 'os: "linux"'
MAC = 'os: "macos"'
BOTH = LINUX + ', ' + MAC
OK = (42, b'', b'')


def forms():
    # label, service, operation, effective Linux availability (None for invalid)
    for label, args, linux in [
        ('linux', LINUX, True), ('mac', MAC, False), ('windows', 'os: "windows"', False),
        ('wasm', 'os: "wasm"', False), ('pair', BOTH, True),
        ('mac_win', MAC + ', os: "windows"', False),
        ('reverse', MAC + ', ' + LINUX, True), ('eq', BOTH.replace(':', ' ='), True),
        ('three', 'os: "windows",\n' + BOTH, True),
        ('others', 'os = "wasm", os: "windows",\n' + MAC, False),
        ('all', BOTH + ', os: "windows", os: "wasm"', True),
        ('newline', MAC + '\n' + LINUX + ',', True),
        ('repeat', LINUX + ', ' + LINUX, True),
        ('arch', 'arch: "x86_64"', None), ('extra', LINUX + ', arch: "x86_64"', None),
        ('unknown', 'os: "plan9"', None), ('bad_key', 'system: "linux"', None),
        ('duplicate', LINUX + ') @target(' + MAC, None), ('empty', '', None),
    ]:
        yield 'op_' + label, None, args, linux
        yield 'service_' + label, args, None, linux
    yield 'disjoint', MAC, LINUX, None
    yield 'disjoint_reverse', LINUX, MAC, None
    yield 'narrow', BOTH, MAC, False
    yield 'inherit', MAC, BOTH, False
    yield 'overlap', BOTH, LINUX, True


def tag(args):
    return '' if args is None else f'@target({args})\n'


def cases():
    # Keep the original regression programs, including the unannotated control.
    arch = 'arch: "x86_64"'
    for name, service, op, want in [
        ('a_two', None, BOTH, 'ok'),
        ('b_swap', None, MAC + ', ' + LINUX, 'ok'),
        ('c_one', None, LINUX, 'ok'),
        ('d_none', None, None, 'ok'),
        ('e_service', BOTH, None, 'ok'),
        ('f_service_one', LINUX, None, 'ok'),
        ('g_arch', None, LINUX + ', ' + arch, 'invalid'),
        ('h_mac_win', None, MAC + ', os: "windows"', 'foreign'),
        ('i_arch_only', None, arch, 'invalid'),
    ]:
        src = (tag(service) + 'extern service C {\n    ' + tag(op).rstrip() +
               '\n    fn pid() -> i32 = "getpid"\n}\n'
               'fn main() -> u8 { provide { C } { if C.pid() > 0 { 42 } else { 1 } } }\n')
        yield name, src, want, False

    for label, service, op, linux in forms():
        for symbol in ('getpid', 'missing_target_pid'):
            decl = (f'{tag(service)}extern service C {{\n{tag(op)}fn pid() -> i32 = "{symbol}"\n}}\n')
            for usage, body in [
                ('unused', '42u8'),
                ('live', 'provide { C } { if C.pid() > 0 { 42u8 } else { 1u8 } }'),
                ('dead', 'if std.os.target_os() == 1u8 { let _ = provide { C } { C.pid() } }\n42u8'),
            ]:
                source = decl + 'pub fn main() -> u8 {\n' + body + '\n}\n'
                want = 'ok'
                if linux is None:
                    want = 'invalid'
                elif usage == 'live':
                    if not linux:
                        want = 'foreign'
                    elif symbol != 'getpid':
                        want = 'link'
                gap = want == 'ok' and linux and symbol != 'getpid'
                yield f'{label}_{usage}_{symbol}', source, want, gap

    # Hold the package modifiers and target lists fixed. Use supported symbols
    # to isolate attribute handling from C callbacks and native host libraries.
    for name, header, attrs, visibility in [
        ('bbat_io_pager_238', tag(BOTH) + 'priv shareable extern', '', ''),
        ('bdu_bpm_terminal_wake_54', 'pub shareable extern', tag(BOTH), 'priv '),
        ('bterm_pty_191', 'pub shareable extern', tag(BOTH), 'priv '),
    ]:
        decl = (f'{header} service C {{\n{attrs}{visibility}fn pid() -> i32 = "getpid";\n'
                f'{visibility}fn other() -> i32 = "getpid";\n}}\n')
        yield name, decl + 'pub fn main() -> u8 { provide { C } { if C.pid() > 0 && C.other() > 0 { 42u8 } else { 1u8 } } }\n', 'ok', False
    for which in ('first', 'second'):
        src = tag(MAC) + '''extern service C {
    fn first() -> i32 = "getpid"
    fn second() -> i32 = "getpid"
}
''' + f'pub fn main() -> u8 {{ provide {{ C }} {{ let _ = C.{which}(); 42u8 }} }}\n'
        yield 'inherited_' + which, src, 'foreign', False


def cpu(job):
    name, folder, want, _ = job
    check = V.run([str(V.CPU), '--db', 'store', 'check', '.'], folder, False)
    assert check.returncode == int(want == 'invalid'), (name, check.stderr)
    for mode in ('dev', 'release'):
        r = V.run(V.oracle(mode=mode), folder, False)
        assert r.returncode == int(want != 'ok'), (name, mode, r.stderr)
        if want == 'ok':
            assert V.observe(folder / ('cpu_' + mode)) == OK, (name, mode)
        else:
            diagnostic = {'foreign': b'and reachable on x86_64-unknown-linux-gnu',
                          'link': b'native link failed', 'invalid': b'@target'}[want]
            assert diagnostic in r.stdout + r.stderr, (name, mode, r.stderr)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gpu', default='build/blood-gpu')
    parser.add_argument('--only', choices=['cpu', 'gpu'])
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=V.BUILD) as work:
        jobs = []
        for name, src, want, gap in cases():
            folder = Path(work) / name
            V.package(folder, {'main.blood': src.encode()})
            jobs.append((name, folder, want, gap))
        if args.only != 'gpu':
            with ThreadPoolExecutor(3) as pool:
                list(pool.map(cpu, jobs))
            print('Blood check, dev and release passed', len(jobs), flush=True)
        if args.only == 'cpu':
            return
        for opts in ([], ['--std', V.library()]):
            batch = [job for job in jobs if opts or '_dead_' not in job[0]]
            req = ''.join(f'{d}/gpu\t{d}/main.blood\n' for _, d, _, _ in batch)
            p = subprocess.run([args.gpu, *opts, '--server'], input=req, text=True,
                               capture_output=True, timeout=180, check=True)
            errors = []
            for (name, folder, want, gap), reply in zip(batch, p.stdout.splitlines(), strict=True):
                if reply == '0':
                    if want != 'ok' or gap or V.observe(folder / 'gpu') != OK:
                        errors.append((name, reply))
                elif reply != '1' or (want == 'ok' and not gap):
                    errors.append((name, reply))
            assert not errors, (errors, p.stderr[:512])
            print(opts, len(batch), 'checked, known missing-symbol gaps', sum(j[3] for j in batch))


if __name__ == '__main__':
    main()
