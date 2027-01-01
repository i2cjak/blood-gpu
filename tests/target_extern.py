"""bench/gpu.sh check python3 tests/target_extern.py --gpu build/blood-gpu

Linux reachability of operations for another OS. Check both Blood modes.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V

DECL = '''extern service MacOnly {
    @target(os: "macos")
    fn unavailable(x: i32) -> i32 = "nonexistent_mac_sym"
}
'''
CALL = 'let _ = provide { MacOnly } { MacOnly.unavailable(0i32) }'
OS = 'std.os.target_os()'
MAC = OS + ' == 1u8'
OK = (42, b'', b'')


def program(body, extra='', decl=DECL):
    return f'{decl}{extra}\npub fn main() -> u8 {{\n{body}\n42u8\n}}\n'


def branch(cond, yes=CALL, no='let _ = 0u8'):
    return f'if {cond} {{ {yes} }} else {{ {no} }}'


def cases():
    # name, source, expected Blood verdict, known gap
    yield 'unused', program(''), True, False
    yield 'live', program(CALL), False, False
    for variant in ('Linux', 'MacOs', 'Windows', 'Wasm'):
        for op in ('is', '==', '!='):
            cond = f'std.os.target() {op} .{variant}'
            linux = (variant == 'Linux') != (op == '!=')
            name = f'enum_{variant}_{op}'
            yield name + '_then', program(branch(cond)), not linux, False
            yield name + '_else', program(branch(cond, 'let _ = 0u8', CALL)), linux, False
    fake = 'fn os.target() -> std.os.Os { .Windows }'
    yield 'enum_user', program(branch('os.target() is .Windows'), fake), False, False
    own = '@derive(std.Eq) enum Os { Linux, Windows }\nfn target() -> Os { .Windows }'
    for op, variant in [('is', 'Windows'), ('==', 'Windows'), ('!=', 'Linux')]:
        yield 'enum_own_' + op, program(branch(f'target() {op} .{variant}'), own), False, False
    yield 'enum_windows', program(branch('std.os.target() is .Windows'),
                                    decl=DECL.replace('macos', 'windows')), True, False
    for op, linux in [('==', False), ('!=', True), ('<', True), ('<=', True), ('>', False), ('>=', False)]:
        test = f'{OS} {op} 1u8'
        yield 'then_' + op, program(branch(test)), not linux, False
        yield 'else_' + op, program(branch(test, 'let _ = 0u8', CALL)), linux, False
    for side in (0, 1):
        for test, dead in [(OS + ' >= 2u8', True), (OS + ' < 2u8', False)]:
            for op in ('&&', '||'):
                cond = f' {op} '.join([test, 'flag()'][::1-2*side])
                yield cond, program(branch(cond), 'fn flag() -> bool { true }'), dead and op == '&&', False
    for name, body in [('loop', 'loop { '+CALL+'; break }'),
                       ('match', 'match 1u8 { 1u8 => { '+CALL+' }, _ => {} }')]:
        yield name, program(branch(MAC, body)), True, False
    apply = 'fn apply(cb: (u8) -> u8) { let _ = cb(1u8) }'
    for op in ('==', '!='):
        body = 'provide { MacOnly } { if '+OS+' '+op+' 1u8 { apply({ x => let _ = MacOnly.unavailable(0i32); x }) } }'
        yield 'callback_'+op, program(body, apply), op == '==', False
    guard = 'if std.os.target() != .MacOs { return 42u8 }'
    yield 'after_enum', program(guard+'\n'+CALL), True, False
    yield 'after_nested', program('if false { '+guard+' }\n'+CALL), False, False
    yield 'dead_return_arg', program(guard+'\n'+CALL.replace('0i32', 'true')), False, False
    yield 'after', program(branch(MAC)+'\n'+CALL), False, False
    yield 'dead_type_error', program(branch(MAC, 'let n: bool = 0u8; '+CALL)), False, False
    yield 'local_std', program('let std = 1u8\n'+branch(MAC)), False, False
    yield 'param_std', program('provide { MacOnly } { let _ = examine(1u8) }',
        'fn examine(std: u8) -> u8 needs { MacOnly } { if '+MAC+' { let _ = MacOnly.unavailable(0i32) }; 42u8 }'), False, False
    yield 'namespace', program(branch('os.target_os() == 1u8'), 'fn os.target_os() -> u8 { 1u8 }'), False, False
    yield 'shadow', program('let target_os: fn() -> u8 = { => 1u8 }\n'+branch('target_os() == 1u8')), False, False
    known = DECL.replace('nonexistent_mac_sym', 'close')
    yield 'known_live', program(CALL, decl=known), False, False
    yield 'known_dead', program(branch(MAC), decl=known), True, False
    yield 'windows', program(branch(OS+' >= 2u8'), decl=DECL.replace('macos','windows')), True, False
    yield 'private', program(branch(MAC), decl=DECL.replace('fn unavailable','priv fn unavailable')), True, False
    for tag, cond, dead in [('mac', MAC, True), ('linux', OS+' != 1u8', False)]:
        yield 'while_'+tag, program('while '+cond+' { '+CALL+'; break }'), dead, False
        body = 'while '+cond+' { if stop() { break }; '+CALL+' }'
        yield 'while_break_first_'+tag, program(body, 'fn stop() -> bool { false }'), dead, False
        yield 'after_'+tag, program('if '+cond+' { return 42u8 }\n'+CALL), not dead, False
        chain = 'if '+OS+' == 2u8 { let _ = 0u8 } else '+branch(cond)
        yield 'chain_'+tag, program(chain), dead, False
        op = 'MacOnly.unavailable(0i32)'
        rhs = 'provide { MacOnly } { if '+cond+' && '+op+' == 0 { let _ = 0u8 } }'
        yield 'rhs_'+tag, program(rhs), dead, False
        cb = 'provide { MacOnly } { apply({ x => if '+cond+' { let _ = '+op+' }; x }) }'
        yield 'guard_cb_'+tag, program(cb, apply), dead, False
        neg = '!('+OS+(' == ' if dead else ' != ')+'0u8)'
        yield 'not_'+tag, program(branch(neg)), dead, False
        first = ('1u8' if dead else '0u8')+' == '+OS
        yield 'first_'+tag, program(branch(first)), dead, False
        bare = OS+' == '+('1' if dead else '0')
        yield 'bare_'+tag, program(branch(bare)), dead, False
    # These need interprocedural reachability or tracking a local through assignments.
    helper = 'fn helper() -> u8 needs { MacOnly } { let _ = MacOnly.unavailable(0i32); 42u8 }'
    yield 'helper', program('provide { MacOnly } { if '+MAC+' { let _ = helper() } }', helper), True, True
    yield 'let_os', program('let os = '+OS+'\n'+branch('os == 1u8')), True, True
    yield 'mutated', program('let os = '+OS+'\nos = 1u8\n'+branch('os == 1u8')), False, False
    yield 'constant', program(branch('OS == 1u8'), 'const OS: u8 = '+OS), False, False


def check_cpu(case):
    name, folder, accepted, gap = case
    if name in ('live', 'known_live') or name.startswith(('enum_', 'while_', 'after_', 'chain_', 'rhs_', 'guard_cb_', 'not_', 'first_', 'bare_')) or gap:
        V.run([str(V.CPU), '--db', 'store', 'check', '.'], folder)
    for mode in ('dev', 'release'):
        built = V.run(V.oracle(mode=mode), folder, False)
        if not accepted:
            diagnostic = {'dead_return_arg': b'rejected type_mismatch:',
                          'dead_type_error': b'rejected type_mismatch:',
                          'local_std': b'rejected unknown_field:',
                          'param_std': b'rejected unknown_field:'}.get(name, b'and reachable on x86_64-unknown-linux-gnu')
            assert built.returncode == 1 and diagnostic in built.stderr + built.stdout, (name, mode, built.stderr)
            continue
        assert built.returncode == 0, (name, mode, built.stderr)
        assert V.observe(folder / ('cpu_'+mode)) == OK, (name, mode)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--gpu', default='build/blood-gpu')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=V.BUILD) as work:
        jobs = []
        for i, (name, source, accepted, gap) in enumerate(cases()):
            folder = Path(work) / str(i)
            V.package(folder, {'main.blood': source.encode()})
            jobs.append((name, folder, accepted, gap))
        with ThreadPoolExecutor(3) as pool:
            list(pool.map(check_cpu, jobs))
        print('Blood dev and release agreed on', len(jobs), 'cases', flush=True)
        for options, batch in [([], jobs[:2]), (['--std', V.library()], jobs)]:
            # Reachable foreign symbols fail only at build time. A bad
            # argument is still rejected by check, even behind a return.
            checks = {'live': '0', 'known_live': '0', 'after_enum': '0',
                      'after_nested': '0', 'dead_return_arg': '1'}
            selected = [(name, d) for name, d, _, _ in batch if name in checks]
            requests = ''.join(f'--check\t{d}/main.blood\n' for _, d in selected)
            p = subprocess.run([args.gpu, *options, '--server'], text=True, capture_output=True,
                               input=requests, timeout=90, check=True)
            assert p.stdout.splitlines() == [checks[name] for name, _ in selected], (p.stdout, p.stderr)
            requests = ''.join(f'{d}/gpu\t{d}/main.blood\n' for _, d, _, _ in batch)
            p = subprocess.run([args.gpu, *options, '--server'], text=True, capture_output=True,
                               input=requests, timeout=90, check=True)
            bad = []
            for (name, folder, accepted, gap), code in zip(batch, p.stdout.splitlines(), strict=True):
                if code == '0':
                    result = V.observe(folder / 'gpu')
                    if not accepted or gap or result != OK:
                        bad.append((name, result))
                elif code != '1' or (accepted and not gap):
                    bad.append((name, code))
            assert not bad, (bad, p.stderr)
            print(len(batch), 'checked, known gaps', sum(j[3] for j in batch))


if __name__ == '__main__':
    main()
