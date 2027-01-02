"""bench/gpu.sh check python3 tests/race_ok.py --only gpu --gpu BINARY"""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V

PROGRAM = '''struct E { code: u8 }
fn say(n: u8) -> u8 needs { std.sys.Stdio } { std.sys.Stdio.eprintln("$n"); n }
fn bad(n: u8) -> u8 needs { std.sys.Stdio } fails { E } { std.sys.Stdio.eprintln("$n"); fail E { code: n } }
pub fn main() -> u8 needs { std.sys.Stdio } {
    provide { std.tasks.Tasks = std.tasks.Tasks.Deterministic } {
        BODY
    }
}
'''

# The stderr trace checks that all arms run, even after a winner.
RUN = {
    'one': ('race_ok { 42u8 }', b''),
    'first': ('race_ok { say(42u8), say(3u8) }', b'42\n3\n'),
    'middle': ('race_ok { bad(2u8)?, say(42u8), say(3u8) }', b'2\n42\n3\n'),
    'late_error': ('race_ok { say(42u8), bad(1u8)? }', b'42\n1\n'),
    'errors': ('try { race_ok { bad(42u8)?, bad(2u8)? } } catch { E { code } => code }', b'42\n2\n'),
    'never': ('race_ok { { fail E { code: 2u8 } }, say(42u8) }', b'42\n'),
    'nested': ('race_ok { race_ok { say(42u8), say(3u8) }, say(5u8), }', b'42\n3\n5\n'),
}
REFUSE = {
    'empty': ('race_ok { }', 'syntax_error'),
    'mismatch': ('race_ok { 42u8, true }', 'type_mismatch'),
    'unhandled': ('race_ok { bad(1u8)?, bad(2u8)? }', 'unhandled_failure'),
    'write': ('let x = 1u8; race_ok { { x = 42u8; x }, 42u8 }', 'worker_violation'),
}


BOUNDARY = '''struct E { a: u8 }
struct W { t: std.tasks.CancelToken }
linear struct H { n: u8 }
fn eat(move h: H) -> u8 { let H { n } = h; n }
fn may(x: u8) -> u8 fails { E } { if x == 0 { fail E { a: 1u8 } }; x }
EXTRA
pub fn main() -> u8 {
    provide { std.tasks.Tasks = std.tasks.Tasks.Deterministic } {
        BODY
    }
}
'''

# Helper definitions, arm context, and Blood's stderr or refusal category.
BOUNDARIES = {
    'break_in_arm': ('', 'let n = 0u8\nloop { n = race_ok { { break }, 42u8 }\nbreak }\nn', 'region_escape_loop_control'),
    'in_fork_cap': ('', 'let x: Vec<u8> = [42u8]\nscope { let t = fork { race_ok { x[0], 42u8 } }\nt.join_ok() }', b''),
    'token_outer': ('', 'scope { let t = std.tasks.scope_token()\nlet k = race_ok { if t.is_cancelled() { 1u8 } else { 42u8 }, 42u8 }\nk }', b''),
    'write_after': ('', 'let x: Vec<u8> = [42u8]\nlet n = race_ok { x[0], 42u8 }\nx.push(1u8)\nn', b''),
    'scope_fork_in_arm': ('', 'race_ok { scope { let t = fork { 42u8 }\nt.join_ok() }, 42u8 }', 'worker_violation'),
    'fork_in_arm': ('', 'race_ok { { let t = fork { 42u8 }\nt.join_ok() }, 42u8 }', 'service_wiring'),
    'return_in_arm': ('', 'race_ok { { if 1u8 == 1u8 { return 42u8 }\n42u8 }, 42u8 }', 'jump_out_of_defer'),
    'linear_outer_fails': ('fn g() -> u8 needs { std.tasks.Tasks } fails { E } { let h = H { n: 42u8 }\nlet k = race_ok { may(0u8)?, may(42u8)? }\nlet _ = eat(move h)\nk }\n', 'try { g()? } catch { E { .. } => 1u8 }', 'linear_not_consumed'),
    'defer_outer_fails': ('fn g() -> u8 needs { std.tasks.Tasks } fails { E } { let h = H { n: 42u8 }\ndefer { let _ = eat(move h) }\nrace_ok { may(0u8)?, may(42u8)? } }\n', 'try { g()? } catch { E { .. } => 1u8 }', b''),
    'nested_arm_local': ('', 'race_ok { { let y: Vec<u8> = [42u8]\nlet k = race_ok { y[0], 42u8 }\ny.push(1u8)\nk }, 42u8 }', b''),
    'nested_write_arm_local': ('', 'race_ok { { let y: Vec<u8> = [42u8]\nrace_ok { { y.push(1u8)\n42u8 }, 42u8 } }, 42u8 }', 'worker_violation'),
    'view_result': ('', 'let x: Vec<u8> = [42u8]\nlet v = race_ok { x[..], x[..] }\nv[0]', 'view_escapes'),
    'linear_result': ('', 'let h = race_ok { H { n: 42u8 }, H { n: 42u8 } }\neat(move h)', 'linear_not_consumed'),
    'outer_linear_caught': ('', 'let h = H { n: 42u8 }\nlet k = try { race_ok { may(0u8)?, may(0u8)? } } catch { E { .. } => 42u8 }\nlet _ = eat(move h)\nk', b''),
    'outer_linear_one_infallible': ('', 'let h = H { n: 42u8 }\nlet k = race_ok { 42u8, may(0u8)? }\nlet _ = eat(move h)\nk', b''),
    'scope_in_arm': ('', 'race_ok { scope { let t = std.tasks.scope_token()\nif t.is_cancelled() { 1u8 } else { 42u8 } }, 42u8 }', b''),
    'task_pending_fails': ('fn g() -> u8 needs { std.tasks.Tasks } fails { E } { scope { let t = fork { 1u8 }\nlet k = race_ok { may(0u8)?, may(0u8)? }\nk + t.join_ok() } }\n', 'try { g()? } catch { E { .. } => 42u8 }', 'linear_not_consumed'),
    'tok_error': ('', 'try { scope { let t = std.tasks.scope_token()\nrace_ok { fail W { t }, fail W { t } } } } catch { W { t } => if t.is_cancelled() { 1u8 } else { 42u8 } }', 'view_escapes'),
    'tok_escape_struct': ('', 'let o = scope { let t = std.tasks.scope_token()\nrace_ok { W { t }, W { t } } }\nif o.t.is_cancelled() { 1u8 } else { 42u8 }', 'view_escapes'),
    'tok_escape': ('', 'let o = scope { let t = std.tasks.scope_token()\nrace_ok { t, t } }\nif o.is_cancelled() { 1u8 } else { 42u8 }', 'view_escapes'),
    'tok_in_arm': ('', 'scope { race_ok { { let t = std.tasks.scope_token()\nif t.is_cancelled() { 1u8 } else { 42u8 } }, 42u8 } }', 'service_wiring'),
    'tok_inside': ('', 'scope { let t = std.tasks.scope_token()\nlet o = race_ok { t, t }\nif o.is_cancelled() { 1u8 } else { 42u8 } }', 'view_escapes'),
    'write_outer_loop_break': ('', 'for i in 0u8..2 { let k = race_ok { { for j in 0u8..3 { if j == 1 { break } }\n42u8 }, 42u8 }\nif k == 42 { break } }\n42u8', b''),
}

def main(run=RUN, refuse=REFUSE, boundaries=BOUNDARIES):
    parser = argparse.ArgumentParser()
    parser.add_argument('--gpu', default='build/blood-gpu')
    parser.add_argument('--only', choices=['cpu', 'gpu'])
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=V.BUILD) as work:
        jobs = {n: (PROGRAM.replace('BODY', body), expected)
                for n, (body, expected) in {**run, **refuse}.items()}
        for n, (extra, body, expected) in boundaries.items():
            jobs[n] = (BOUNDARY.replace('EXTRA', extra).replace('BODY', body), expected)
        req = ''
        for name, (source, expected) in jobs.items():
            folder = Path(work) / name
            V.package(folder, {'main.blood': source.encode()})
            req += f'{folder}/gpu\t{folder}/main.blood\n'
            if args.only == 'gpu':
                continue
            for mode in ('dev', 'release'):
                r = V.run(V.oracle(mode=mode), folder, False)
                if isinstance(expected, str):
                    assert r.returncode == 1 and ('rejected ' + expected + ':').encode() in r.stdout + r.stderr, (name, mode, r)
                else:
                    assert r.returncode == 0, (name, mode, r)
                    got = V.observe(folder / ('cpu_' + mode))
                    assert got == (42, b'', expected), (name, mode, got)
        if args.only != 'cpu':
            p = subprocess.run([args.gpu, '--std', V.library(), '--server'],
                               input=req, text=True, capture_output=True, check=True, timeout=180)
            for name, reply in zip(jobs, p.stdout.splitlines(), strict=True):
                assert reply == str(int(isinstance(jobs[name][1], str))), (name, reply, p.stderr)
                if reply == '0':
                    got = V.observe(Path(work) / name / 'gpu')
                    assert got == (42, b'', jobs[name][1]), (name, got)
        print(Path(sys.argv[0]).stem, args.only or 'cpu and gpu', len(jobs), 'passed')


if __name__ == '__main__':
    main()
