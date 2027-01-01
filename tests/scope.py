"""bench/gpu.sh check python3 tests/scope.py

Compare lexical scopes and the boundary of deterministic support with Blood.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V

token = 'std.tasks.scope_token()'
fork = 'fork { 42u8 }'
bind = 'let t = ' + fork + '; '
vec = 'let xs: Vec<u8> = [42u8]; '
read = 'let t = fork { xs[0] }; '
bodies = {
    'empty': 'scope { 42u8 }',
    'limit': 'scope(max_concurrency = 1u64) { 42u8 }',
    'token': 'scope { let tok = TOKEN; if tok.is_cancelled() { 1u8 } else { 42u8 } }',
    'token_outside': 'let _ = TOKEN; 42u8',
    'token_result': 'let tok = scope { TOKEN }; if tok.is_cancelled() { 42u8 } else { 1u8 }',
    'token_wrapped': 'let (tok,n) = scope { (TOKEN,42u8) }; if tok.is_cancelled() { n } else { 1u8 }',
    'token_outer': 'scope { let tok = TOKEN; scope { if tok.is_cancelled() { 1u8 } else { 42u8 } } }',
    'token_inner': 'scope { let tok = scope { TOKEN }; if tok.is_cancelled() { 42u8 } else { 1u8 } }',
    'cancel_nested': 'scope { let tok = TOKEN; tok.cancel(); scope { if TOKEN.is_cancelled() { 42u8 } else { 1u8 } } }',
    'task_outside': bind+'t.join_ok()',
    'task_result': 'let t = scope { '+fork+' }; t.join_ok()',
    'task_tuple': 'let (t,n) = scope { ('+fork+',0u8) }; t.join_ok() + n',
    'task_inner': 'scope { let t = scope { '+fork+' }; t.join_ok() }',
    'task_outer': 'scope { '+bind+'scope { t.join_ok() } }',
    'join': 'scope { '+bind+'t.join_ok() }',
    'cancel': 'scope { '+bind+'t.cancel(); 42u8 }',
    'drop': 'scope { '+bind+'42u8 }',
    'discard': 'scope { let _ = '+fork+'; 42u8 }',
    'double': 'scope { '+bind+'let n = t.join_ok(); t.join_ok() + n }',
    'cancel_join': 'scope { '+bind+'t.cancel(); t.join_ok() }',
    'capture_number': 'let x = 42u8; scope { let t = fork { x }; t.join_ok() }',
    'capture_write': 'let x = 0u8; scope { let t = fork { x = 42u8; x }; t.join_ok() }',
    'capture_read': vec+'scope { '+read+'t.join_ok() }',
    'write_before_join': vec+'scope { '+read+'xs.push(0u8); t.join_ok() }',
    'write_after_join': vec+'scope { '+read+'let n = t.join_ok(); xs.push(0u8); n }',
    'write_after_scope': vec+'let n = scope { '+read+'t.join_ok() }; xs.push(0u8); n',
    'capture_token': 'scope { let tok = TOKEN; let t = fork { if tok.is_cancelled() { 1u8 } else { 42u8 } }; t.join_ok() }',
    'token_in_fork': 'scope { let t = fork { let _ = TOKEN; 42u8 }; t.join_ok() }',
    'fork_in_fork': 'scope { let t = fork { let child = '+fork+'; child.join_ok() }; t.join_ok() }',
    'new_scope_in_fork': 'scope { let t = fork { scope { let _ = TOKEN; 42u8 } }; t.join_ok() }',
    'raw_frame': 'let _ = std.tasks.Tasks.scope_enter(std.tasks.Tasks.scope_context(.None), .None); 42u8',
    'early_return': 'scope { return 42u8 }',
    'limit_word': 'scope(max_concurrency = 1u32) { 42u8 }',
    'limit_bare': 'scope(max_concurrency = 1) { 42u8 }',
    'limit_bad': 'scope(max_concurrency = 1u8) { 42u8 }',
    'limit_expr': 'scope(max_concurrency = 1 + 1) { 42u8 }',
    'deferred': 'let n = 0u8; scope { defer { n = 42u8 }; () }; n',
    'break_exit': 'loop { scope { break 42u8 } }',
    'continue_exit': 'let n = 0u8; while n < 42u8 { n = n + 1u8; scope { continue } }; n',
    'new_root': 'scope { TOKEN.cancel() }; scope { if TOKEN.is_cancelled() { 1u8 } else { 42u8 } }',
    'child_cancel': 'scope { scope { TOKEN.cancel() }; if TOKEN.is_cancelled() { 1u8 } else { 42u8 } }',
}
extra = {
    'drain_a_helper_outer': ('fn mv(move v: Vec<std.tasks.Task<u8, std.tasks.NoError>>, mut out: Vec<std.tasks.Task<u8, std.tasks.NoError>>) needs { std.tasks.Tasks } { for t in move v { out.push(move t) } }\n', 'let n = 0u8\n    let x: Vec<u8> = [42u8]\nlet o: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nscope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nv.push(fork { x[0] })\nmv(move v, mut o) }\nfor t in move o { n += t.join_ok() }\nn'),
    'drain_field_push': ('struct B { v: Vec<std.tasks.Task<u8, std.tasks.NoError>> }\nfn mv(move v: Vec<std.tasks.Task<u8, std.tasks.NoError>>, mut out: B) needs { std.tasks.Tasks } { for t in move v { out.v.push(move t) } }\n', 'let n = 0u8\n    let o = B { v: [] }\nscope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nv.push(fork { 42u8 })\nmv(move v, mut o) }\n42u8'),
    'drain_local_drop': ('fn mv(move v: Vec<std.tasks.Task<u8, std.tasks.NoError>>) needs { std.tasks.Tasks } { let o: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nfor t in move v { o.push(move t) } }\n', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nv.push(fork { 42u8 })\nmv(move v)\n42u8 }'),
    'drain_local_rename_drop': ('fn mv(move v: Vec<std.tasks.Task<u8, std.tasks.NoError>>) needs { std.tasks.Tasks } { let o = move v }\n', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nv.push(fork { 42u8 })\nmv(move v)\n42u8 }'),
    'drain_local_drained': ('fn mv(move v: Vec<std.tasks.Task<u8, std.tasks.NoError>>) needs { std.tasks.Tasks } { let o: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nfor t in move v { o.push(move t) }\nfor t in move o { t.cancel() } }\n', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nv.push(fork { 42u8 })\nmv(move v)\n42u8 }'),
    'drain_mut_bytes': ('fn mv(move v: Vec<std.tasks.Task<u8, std.tasks.NoError>>, mut k: Vec<u8>) needs { std.tasks.Tasks } { for t in move v { k.push(t.join_ok()) } }\n', 'let n = 0u8\n    let o: Vec<u8> = []\nscope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nv.push(fork { 42u8 })\nmv(move v, mut o)\n() }\no[0]'),
    'drain_mut_num': ('fn mv(move v: Vec<std.tasks.Task<u8, std.tasks.NoError>>, mut k: u8) needs { std.tasks.Tasks } { for t in move v { k += t.join_ok() } }\n', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\nv.push(fork { 42u8 })\nmv(move v, mut n)\nn }'),
    'drain_u_with_cap': ('', 'let n = 0u8\n    let x: Vec<u8> = [42u8]\nscope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = Vec.with_capacity(4)\nv.push(fork { x[0] })\nfor t in move v { n += t.join_ok() }\nn }'),
    'fork_defer_cancel_cap': ('', 'let n = 42u8\nlet out = 0u8\nscope {\nlet t = fork { n }\ndefer t.cancel()\nout = n\n}\nout'),
    'fork_defer_cancel_set': ('', 'let n = 42u8\nlet out = 0u8\nscope {\nlet t = fork { n }\ndefer t.cancel()\nout = 42u8\nn = 1\n}\nout'),
    'fork_linear_before': ('linear struct L { n: u8 }', 'let l = L { n: 42u8 }\nscope {\nlet t = fork { 1u8 }\nt.cancel()\nlet L { n } = l\nn\n}'),
    'fork_linear_in': ('linear struct L { n: u8 }', 'scope {\nlet t = fork {\nlet l = L { n: 42u8 }\nlet L { n } = l\nn\n}\nt.join_ok()\n}'),
    'fork_num_set': ('', 'let n = 42u8\nscope {\nlet t = fork { n }\nn = 1\nt.join_ok()\n}'),
    'fork_num_set_after': ('', 'let n = 42u8\nscope {\nlet t = fork { n }\nlet a = t.join_ok()\nn = 1\na + n - 1\n}'),
    'fork_own_moved': ('', 'scope {\nlet t = fork {\nlet v: Vec<u8> = [42u8]\nlet u = move v\nu[0]\n}\nt.join_ok()\n}'),
    'fork_param_clo': ('fn go(f: || -> u8) -> u8 needs { std.tasks.Tasks } { scope {\n let t = fork { f() }\n t.join_ok()\n} }', 'let n = 42u8\ngo(|| n)'),
    'fork_param_fn': ('fn one(a: u8) -> u8 { a + 1 }\nfn go(f: fn(u8) -> u8) -> u8 needs { std.tasks.Tasks } { scope {\n let t = fork { f(41) }\n t.join_ok()\n} }', 'go(one)'),
    'fork_part_str_push': ('', 'let s: str = "abc"\nscope {\nlet t = fork { "{s}x".len() }\ns.push("d")\n(t.join_ok() + 38).to_u8()\n}'),
    'fork_ret_cap_clone': ('', 'let xs: Vec<u8> = [42u8]\nscope {\nlet t = fork { xs.clone() }\nlet r = t.join_ok()\nr[0]\n}'),
    'fork_ret_own_vec': ('', 'scope {\nlet t = fork {\nlet v: Vec<u8> = [42u8]\nv\n}\nlet r = t.join_ok()\nr[0]\n}'),
    'fork_worker_defer': ('', 'let n = 42u8\nscope {\nlet t = fork {\nlet k = n\ndefer { k = 0 }\nk\n}\nt.join_ok()\n}'),
    'fork_fail_in': ('struct Bad { n: u8 }\nfn f(n: u8) -> u8 fails { Bad } { if n == 0 { fail Bad { n: 42 } }; n }', 'scope {\nlet t = fork { f(0u8)? }\nmatch t.join() {\n.Ok(x) => x\n.Err(e) => e.n\n}\n}'),
    'fork_if_is_vec': ('', 'let o: Option<Vec<u8>> = .Some([42u8])\nif o is .Some(x) {\nscope {\nlet t = fork { x[0] }\nt.join_ok()\n}\n} else { 0u8 }'),
    'fork_item_cap': ('', 'let o: Vec<Vec<u8>> = [[40u8], [2u8]]\nlet s = 0u8\nfor x in o {\ns += scope {\nlet t = fork { x[0] }\nt.join_ok()\n}\n}\ns'),
    'fork_join_then_push': ('', 'let v: Vec<u8> = [42u8]\nscope {\nlet t = fork { v[0] }\nlet r = t.join_ok()\nv.push(1u8)\nr\n}'),
    'fork_loop_forks': ('', 'let s = 0u8\nfor i in 0u8..3 {\ns += scope {\nlet t = fork { i + 13 }\nt.join_ok()\n}\n}\ns'),
    'fork_loop_in_scope': ('', 'let s = 0u8\nscope {\nfor i in 0u8..3 {\nlet t = fork { i + 13 }\ns += t.join_ok()\n}\n}\ns'),
    'fork_mut_param': ('fn go(mut v: Vec<u8>) -> u8 needs { std.tasks.Tasks } { scope {\n let t = fork { v[0] }\n t.join_ok()\n} }', 'let v: Vec<u8> = [42u8]\ngo(mut v)'),
    'fork_mut_param_num': ('fn go(mut v: u8) -> u8 needs { std.tasks.Tasks } { scope {\n let t = fork { v }\n t.join_ok()\n} }', 'let v = 42u8\ngo(mut v)'),
    'fork_nested_clo': ('', 'let v: Vec<u8> = [42u8]\nscope {\nlet t = fork { v.any(|x| x == 42) }\nif t.join_ok() { 42u8 } else { 1u8 }\n}'),
    'fork_pat_cap': ('', 'let o: Option<u8> = .Some(42u8)\nmatch o {\n.Some(x) => scope {\nlet t = fork { x }\nt.join_ok()\n}\n.None => 0u8\n}'),
    'fork_ret_rec_vec': ('struct R { v: Vec<u8> }', 'scope {\nlet t = fork {\nlet v: Vec<u8> = [42u8]\nR { v }\n}\nlet r = t.join_ok()\nr.v[0]\n}'),
    'fork_ret_str_lit': ('', 'scope {\nlet t = fork { "ab" }\n(t.join_ok().len() + 40).to_u8()\n}'),
    'fork_two_forks': ('', 'let v: Vec<u8> = [40u8, 2]\nscope {\nlet a = fork { v[0] }\nlet b = fork { v[1] }\nlet x = a.join_ok()\nx + b.join_ok()\n}'),
    'fork_vec_read': ('', 'let v: Vec<u8> = [42u8]\nscope {\nlet t = fork { v[0] }\nlet n = v.len()\nlet r = t.join_ok()\nr + n.to_u8() - 1\n}'),
    'fork_clo_ret': ('', 'let v: Vec<u8> = [41u8, 42]\nscope {\nlet t = fork { if v.any(|x| { if x == 41 { return false }\nx == 42 }) { 42u8 } else { 1u8 } }\nt.join_ok()\n}'),
    'fork_generic_param': ('fn go<A: Copy>(v: A) -> A needs { std.tasks.Tasks } { scope {\n let t = fork { v }\n t.join_ok()\n} }', 'go(42u8)'),
    'fork_let_join': ('', 'let out = 0u8\nscope {\nlet t = fork { 42u8 }\nout = 42u8\nlet _ = std.tasks.Task.join<u8, std.tasks.NoError>(move t)\n}\nout'),
    'fork_match_join': ('', 'scope {\nlet t = fork { 42u8 }\nmatch std.tasks.Task.join<u8, std.tasks.NoError>(move t) {\nResult.Ok { value } => value\nResult.Err { .. } => 0u8\n}\n}'),
    'fork_own_push': ('', 'scope {\nlet t = fork {\nlet v: Vec<u8> = []\nv.push(42u8)\nv[0]\n}\nt.join_ok()\n}'),
    'fork_run_workers': ('', 'let b = 20u8\nscope {\nlet t: std.tasks.Task<Vec<u8>, std.tasks.NoError> = fork {\nstd.tasks.run_workers<u8>(2u64, |k: u64| -> u8 { b + k.to_u8() })\n}\nlet s = 1u8\nfor r in move t.join_ok() { s += r }\ns\n}'),
    'fork_run_workers_move': ('', 'let b: Vec<u8> = [20u8]\nscope {\nlet t: std.tasks.Task<Vec<u8>, std.tasks.NoError> = fork {\nstd.tasks.run_workers<u8>(2u64, |k: u64| -> u8 { b[0] + k.to_u8() })\n}\nlet s = b[0] - 19\nfor r in move std.tasks.Task.join_ok<Vec<u8>>(move t) { s += r }\ns\n}'),
    'fork_slice_param': ('fn go(v: [u8]) -> u8 needs { std.tasks.Tasks } { scope {\n let t = fork { v[0] }\n t.join_ok()\n} }', 'let v: Vec<u8> = [42u8]\ngo(v[..])'),
    'fork_defer_cancel_join': ('', 'let n = 42u8\nscope {\nlet t = fork { n }\ndefer t.cancel()\nt.join_ok()\n}'),
    'fork_let_fn': ('fn one(a: u8) -> u8 { a + 1 }', 'let f: fn(u8) -> u8 = one\nscope {\nlet t = fork { f(41) }\nt.join_ok()\n}'),
    'fork_let_fn_set': ('fn one(a: u8) -> u8 { a + 1 }\nfn two(a: u8) -> u8 { a }', 'let f: fn(u8) -> u8 = one\nscope {\nlet t = fork { f(41) }\nf = two\nt.join_ok()\n}'),
    'fork_linear_in_lost': ('linear struct L { n: u8 }', 'scope {\nlet t = fork {\nlet l = L { n: 42u8 }\nl.n\n}\nt.join_ok()\n}'),
    'fork_moved_before': ('', 'let v: Vec<u8> = [42u8]\nlet u = move v\nscope {\nlet t = fork { v[0] }\nt.join_ok()\n}'),
    'fork_own_moved_twice': ('', 'scope {\nlet t = fork {\nlet v: Vec<u8> = [42u8]\nlet u = move v\nu[0] + v[0]\n}\nt.join_ok()\n}'),
    'fork_ret_cap_vec': ('', 'let xs: Vec<u8> = [42u8]\nscope {\nlet t = fork { xs }\nlet r = t.join_ok()\nr[0]\n}'),
    'fork_ret_cap_view': ('', 'let xs: Vec<u8> = [42u8]\nscope {\nlet t = fork { xs[..] }\nlet r = t.join_ok()\nr[0]\n}'),
    'fork_ret_cap_view_set': ('', 'let xs: Vec<u8> = [42u8]\nscope {\nlet t = fork { xs[..] }\nlet r = t.join_ok()\nxs = [1u8]\nr[0]\n}'),
    'fork_ret_own_view': ('', 'scope {\nlet t = fork {\nlet v: Vec<u8> = [42u8]\nv[..]\n}\nlet r = t.join_ok()\nr[0]\n}'),
    'fork_arr_set': ('', 'let a = [42u8, 1]\nscope {\nlet t = fork { a[0] }\na[0] = 7\nt.join_ok()\n}'),
    'fork_copy_assign': ('@derive(Copy) struct P { a: u8, b: u8 }', 'let p = P { a: 42u8, b: 1 }\nscope {\nlet t = fork { p.a }\np = P { a: 1u8, b: 1 }\nt.join_ok()\n}'),
    'fork_copy_set': ('@derive(Copy) struct P { a: u8, b: u8 }', 'let p = P { a: 42u8, b: 1 }\nscope {\nlet t = fork { p.a }\np.a = 7\nt.join_ok()\n}'),
    'fork_opt_set': ('', 'let v: Option<u8> = .Some(42u8)\nscope {\nlet t = fork { v ?? 1u8 }\nv = .None\nt.join_ok()\n}'),
    'fork_ret_rec_view': ('@derive(Copy) struct S { v: view [u8] }', 'let v: Vec<u8> = [42u8]\nscope {\nlet t = fork { S { v: v[..] } }\nlet r = t.join_ok()\nr.v[0]\n}'),
    'fork_ret_str_cap': ('', 'let s: str = "ab"\nscope {\nlet t = fork { s }\n(t.join_ok().len() + 40).to_u8()\n}'),
    'fork_str_len_push': ('', 'let s: str = "abc"\nscope {\nlet t = fork { s.len() }\ns.push("d")\n(t.join_ok() + 39).to_u8()\n}'),
    'fork_str_move': ('', 'let s: str = "abc"\nscope {\nlet t = fork { s.len() }\nlet u = move s\n(t.join_ok() + 36 + u.len()).to_u8()\n}'),
    'fork_str_set': ('', 'let s: str = "abc"\nscope {\nlet t = fork { s.len() }\ns = "d"\n(t.join_ok() + 39).to_u8()\n}'),
    'fork_vec_set_item': ('', 'let v: Vec<u8> = [42u8]\nscope {\nlet t = fork { v[0] }\nv[0] = 7\nt.join_ok()\n}'),
    'fork_view_under_push': ('', 'let v: Vec<u8> = [42u8]\nscope {\nlet w = v[..]\nlet t = fork { w[0] }\nv.push(1u8)\nt.join_ok()\n}'),
    'fork_clo_push_in': ('', 'let v: Vec<u8> = [42u8]\nscope {\nlet t = fork {\nlet k: Vec<u8> = [1u8]\nif k.any(|x| { v.push(x)\nx == 1 }) { 42u8 } else { 1u8 }\n}\nt.join_ok()\n}'),
    'fork_clo_set_before_join': ('', 'let v: Vec<u8> = [42u8]\nlet k: Vec<u8> = [1u8]\nscope {\nlet t = fork { if k.any(|x| x + 41 == v[0]) { 42u8 } else { 1u8 } }\nv.push(1u8)\nt.join_ok()\n}'),
    'fork_push_in': ('', 'let v: Vec<u8> = [42u8]\nscope {\nlet t = fork {\nv.push(1u8)\nv[0]\n}\nt.join_ok()\n}'),
    'fork_ret_in_fork': ('', 'scope {\nlet t = fork {\nif true { return 42u8 }\n1u8\n}\nt.join_ok()\n}'),
    'alias': ('', 'scope { let a = std.tasks.scope_token(); let b = a; if b.is_cancelled() { 1u8 } else { 42u8 } }'),
    'assign_out': ('', 'scope { let a = std.tasks.scope_token(); scope { a = std.tasks.scope_token(); () }; if a.is_cancelled() { 1u8 } else { 42u8 } }'),
    'call_arg': ('fn ask(tok: std.tasks.CancelToken) -> bool needs { std.tasks.Tasks } { tok.is_cancelled() }', 'scope { let tok = std.tasks.scope_token(); if ask(tok) { 1u8 } else { 42u8 } }'),
    'call_direct': ('fn ask(tok: std.tasks.CancelToken) -> bool needs { std.tasks.Tasks } { tok.is_cancelled() }', 'scope { if ask(std.tasks.scope_token()) { 1u8 } else { 42u8 } }'),
    'call_ret_in': ('fn same(tok: std.tasks.CancelToken) -> std.tasks.CancelToken { tok }', 'scope { let b = same(std.tasks.scope_token()); if b.is_cancelled() { 1u8 } else { 42u8 } }'),
    'call_ret_out': ('fn same(tok: std.tasks.CancelToken) -> std.tasks.CancelToken { tok }', 'let b = scope { same(std.tasks.scope_token()) }; if b.is_cancelled() { 42u8 } else { 1u8 }'),
    'defer_cancel': ('', 'scope { let t = fork { 1u8 }; defer t.cancel(); 42u8 }'),
    'err_closed': ('struct Bad { n: u8 }\nfn f(n: u8) -> u8 fails { Bad } { if n == 0 { fail Bad { n: 42 } }; n }\nfn closed() -> u8 needs { std.tasks.Tasks } fails { Bad } { scope { let t = fork { 1u8 }; let a = t.join_ok(); let r = f(0u8)?; a + r } }', 'try { closed()? } catch { Bad { n } => n }'),
    'err_held': ('struct Bad { n: u8 }\nfn f(n: u8) -> u8 fails { Bad } { if n == 0 { fail Bad { n: 42 } }; n }\nfn held() -> u8 needs { std.tasks.Tasks } fails { Bad } { scope { let t = fork { 1u8 }; let r = f(0u8)?; t.join_ok() + r } }', 'try { held()? } catch { Bad { n } => n }'),
    'move_cap': ('', 'let xs: Vec<u8> = [42u8]; scope { let t = fork { xs[0] }; let ys = move xs; t.join_ok() }'),
    'ret_held': ('', 'scope { let t = fork { 1u8 }; if false { return 1u8 }; t.join_ok() + 41u8 }'),
    'struct_in': ('struct W { t: std.tasks.CancelToken }', 'scope { let w = W { t: std.tasks.scope_token() }; if w.t.is_cancelled() { 1u8 } else { 42u8 } }'),
    'task_if': ('', 'scope { let t = fork { 42u8 }; if true { t.join_ok() } else { t.cancel(); 1u8 } }'),
    'task_if_one': ('', 'scope { let t = fork { 42u8 }; if true { t.join_ok() } else { 1u8 } }'),
    'list_a_loop_push': ('', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    for i in 0u8..3 { v.push(fork { i + 13 }) }\n    for t in move v { n += t.join_ok() }\n    n }'),
    'list_c_break': ('', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    v.push(fork { 42u8 })\n    for t in move v { n += t.join_ok()\n    break }\n    n }'),
    'list_c_continue_unused': ('', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    v.push(fork { 42u8 })\n    for t in move v { if n == 9 { continue }\n    n += t.join_ok() }\n    n }'),
    'list_b_drain_one_branch': ('', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    v.push(fork { 42u8 })\n    if n == 0 { for t in move v { n += t.join_ok() }\n    () }\n    42u8 }'),
    'empty_helper': ('fn f() { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = [] }', 'f()\n42u8'),
    'empty_drained': ('', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    for t in move v { n += t.join_ok() }\n42u8 }'),
    'empty_plain': ('', 'let n = 0u8\n    scope { let v: Vec<u8> = []\n    42u8 }'),
    'list_b_empty_not_drained': ('', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    42u8 }'),
    'list_d_push_after': ('', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    v.push(fork { 42u8 })\n    for t in move v { n += t.join_ok() }\n    v.push(fork { 1u8 })\n    n }'),
    'list_f_cap_vec': ('', 'let n = 0u8\n    scope { let x: Vec<u8> = [42u8]\n    let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    v.push(fork { x[0] })\n    for t in move v { n += t.join_ok() }\n    n }'),
    'list_d_index_join': ('', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    v.push(fork { 42u8 })\n    let k = v[0].join_ok()\n    for t in move v { n += t.join_ok() }\n    n }'),
    'list_named_cap': ('\n', 'let x: Vec<u8> = [42u8]\n    let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    let t = fork { x[0] }\n    v.push(move t)\n    for t in move v { n += t.join_ok() }\n    n }'),
    'list_new_linear': ('\n', 'let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = Vec.new_linear()\n    v.push_linear(fork { 42u8 })\n    for t in move v { n += t.join_ok() }\n    n }'),
    'list_p_mut': ('fn go(mut x: Vec<u8>) -> u8 needs { std.tasks.Tasks } { let n = 0u8\n scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n v.push(fork { x[0] })\n for t in move v { n += t.join_ok() }\n n } }\n', 'let a: Vec<u8> = [42u8]\n    go(mut a)'),
    'list_helper_move': ('fn sum(move v: Vec<std.tasks.Task<u8, std.tasks.NoError>>) -> u8 needs { std.tasks.Tasks } { let n = 0u8\n for t in move v { n += t.join_ok() }\n n }\n', 'let x: Vec<u8> = [42u8]\n    let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    v.push(fork { x[0] })\n    n = sum(move v)\n    n }'),
    'list_push_after_drain': ('', 'let x: Vec<u8> = [42u8]\n    let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    v.push(fork { x[0] })\n    for t in move v { n += t.join_ok() }\n    x.push(1u8)\n    n }'),
    'list_push_after_scope': ('', 'let x: Vec<u8> = [42u8]\n    let n = 0u8\n    scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []\n    v.push(fork { x[0] })\n    for t in move v { n += t.join_ok() }\n    () }\n    x.push(1u8)\n    n'),
    'task_vec_left': ('', 'scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []; v.push(fork { 42u8 }); 42u8 }'),
    'task_vec_ignore': ('', 'scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []; v.push(fork { 42u8 }); for t in move v { () }; 42u8 }'),
    'task_vec_twice': ('', 'scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []; v.push(fork { 22u8 }); v.push(fork { 20u8 }); let n = 0u8; for t in move v { n += t.join_ok() }; n }'),
    'vec_outer': ('', 'let v: Vec<std.tasks.CancelToken> = []; scope { v.push(TOKEN) }; if v[0].is_cancelled() { 1u8 } else { 42u8 }'),
    'vec_return': ('', 'let v = scope { let v: Vec<std.tasks.CancelToken> = []; v.push(TOKEN); v }; if v[0].is_cancelled() { 1u8 } else { 42u8 }'),
    'vec_twice': ('', 'scope { let v: Vec<std.tasks.CancelToken> = []; v.push(TOKEN); v.push(TOKEN); if v[1].is_cancelled() { 1u8 } else { 42u8 } }'),
    'task_vec': ('', 'scope { let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = []; v.push(fork { 42u8 }); let n = 0u8; for t in move v { n = t.join_ok() }; n }'),
    'vec_in': ('', 'scope { let v: Vec<std.tasks.CancelToken> = []; v.push(std.tasks.scope_token()); if v[0].is_cancelled() { 1u8 } else { 42u8 } }'),
    'view_cap': ('', 'let xs: Vec<u8> = [42u8]; scope { let v = xs[..]; let t = fork { v[0] }; let n = t.join_ok(); n }'),
    'timeout_use': ('', 'try { with_timeout(std.time.seconds(1)) { let t = std.tasks.scope_token(); if t.is_cancelled() { 1u8 } else { 42u8 } } } catch { std.tasks.Timeout { .. } => 0u8 }'),
    'timeout_escape': ('', 'try { let t = with_timeout(std.time.seconds(1)) { std.tasks.scope_token() }; if t.is_cancelled() { 42u8 } else { 1u8 } } catch { std.tasks.Timeout { .. } => 0u8 }'),
}
reject = {
    'drain_a_helper_outer': 'live_view',
    'drain_field_push': 'linear_not_consumed',
    'drain_local_drop': 'linear_not_consumed',
    'drain_local_rename_drop': 'linear_not_consumed',
    'fork_defer_cancel_join': 'use_after_move',
    'fork_let_fn': 'worker_violation',
    'fork_let_fn_set': 'worker_violation',
    'fork_linear_in_lost': 'linear_not_consumed',
    'fork_moved_before': 'use_after_move',
    'fork_own_moved_twice': 'use_after_move',
    'fork_ret_cap_vec': 'moved_read_param',
    'fork_ret_cap_view': 'worker_violation',
    'fork_ret_cap_view_set': 'worker_violation',
    'fork_ret_own_view': 'worker_violation',
    'fork_arr_set': 'live_view',
    'fork_copy_assign': 'live_view',
    'fork_copy_set': 'live_view',
    'fork_opt_set': 'live_view',
    'fork_ret_rec_view': 'worker_violation',
    'fork_ret_str_cap': 'moved_read_param',
    'fork_str_len_push': 'live_view',
    'fork_str_move': 'live_view',
    'fork_str_set': 'live_view',
    'fork_vec_set_item': 'live_view',
    'fork_view_under_push': 'live_view',
    'fork_clo_push_in': 'worker_violation',
    'fork_clo_set_before_join': 'live_view',
    'fork_push_in': 'worker_violation',
    'fork_ret_in_fork': 'jump_out_of_defer',
    'assign_out': 'live_view',
    'call_ret_out': 'live_view',
    'err_held': 'linear_not_consumed',
    'list_c_break': 'linear_not_consumed',
    'list_c_continue_unused': 'linear_not_consumed',
    'list_b_drain_one_branch': 'linear_not_consumed',
    'empty_helper': 'linear_not_consumed',
    'list_b_empty_not_drained': 'linear_not_consumed',
    'list_d_push_after': 'use_after_move',
    'list_f_cap_vec': 'view_escapes',
    'list_d_index_join': 'view_escapes',
    'list_push_after_drain': 'live_view',
    'task_vec_left': 'linear_not_consumed',
    'task_vec_ignore': 'linear_not_consumed',
    'vec_outer': 'live_view',
    'vec_return': 'live_view',
    'move_cap': 'live_view',
    'ret_held': 'linear_not_consumed',
    'task_if_one': 'linear_not_consumed',
    'timeout_escape': 'worker_violation',

    'token_outside': 'service_wiring',
    'token_wrapped': 'live_view',
    'token_result': 'live_view',
    'token_inner': 'live_view',
    'task_outside': 'service_wiring',
    'task_result': 'live_view',
    'task_tuple': 'live_view',
    'task_inner': 'live_view',
    'drop': 'linear_not_consumed',
    'discard': 'linear_not_consumed',
    'double': 'use_after_move',
    'cancel_join': 'use_after_move',
    'capture_write': 'worker_violation',
    'write_before_join': 'live_view',
    'token_in_fork': 'service_wiring',
    'fork_in_fork': 'service_wiring',
    'raw_frame': 'sealed_field_write',

    'limit_bad': 'syntax_error', 'limit_expr': 'syntax_error',
}
gaps = set()
OK = (42, b'', b'')


def cases():
    for name, (prefix, body) in {**extra, **{n: ('', b) for n, b in bodies.items()}}.items():
        src = ('pub fn main() -> u8 {\n    provide { std.tasks.Tasks = std.tasks.Tasks.Deterministic } {\n'
               '        ' + body.replace('TOKEN', token) + '\n    }\n}\n')
        yield name, (prefix + "\n" if prefix else "") + src, reject.get(name, 'ok'), name in gaps
    # Keep the negative helper free of moves, providers and other reasons
    # for the compiler to run ownership checks.
    for method, arg in [('new', ''), ('new_linear', ''), ('with_capacity', '4')]:
        call = f'Vec.{method}({arg})'
        start = f'let v: Vec<std.tasks.Task<u8, std.tasks.NoError>> = {call}'
        src = 'fn f() { ' + start + ' }\npub fn main() -> u8 { f()\n42u8 }\n'
        yield 'empty_' + method + '_bad', src, 'linear_not_consumed', False
        plain = src.replace('std.tasks.Task<u8, std.tasks.NoError>', 'u8')
        yield 'empty_' + method + '_plain', plain, 'ok', False
        drain = ('fn f() needs { std.tasks.Tasks } { ' + start +
                 '\nfor t in move v { let _ = t.join_ok() } }\n'
                 'pub fn main() -> u8 { provide { std.tasks.Tasks = std.tasks.Tasks.Deterministic } { f() }\n42u8 }\n')
        yield 'empty_' + method + '_drain', drain, 'ok', False
    for name in ('pool', 'needs', 'blocking'):
        folder = Path(__file__).with_name('with_std')
        if name in gaps:
            folder = folder / 'gaps' / 'accept'
        src = folder / ('scope_' + name + '.blood')
        yield name, src.read_text(), 'ok', name in gaps


def cpu(job):
    name, folder, want, _ = job
    for mode in ('dev', 'release'):
        r = V.run(V.oracle(mode=mode), folder, False)
        assert r.returncode == int(want != 'ok'), (name, mode, r.stderr)
        if want == 'ok':
            assert V.observe(folder / ('cpu_' + mode)) == OK, (name, mode)
        else:
            assert ('rejected ' + want + ':').encode() in r.stdout + r.stderr, (name, mode, r.stderr, r.stdout)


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
            print('Blood dev and release passed', len(jobs), flush=True)
        if args.only == 'cpu':
            return
        opts = ['--std', V.library()]
        req = ''.join(f'{d}/gpu\t{d}/main.blood\n' for _, d, _, _ in jobs)
        p = subprocess.run([args.gpu, *opts, '--server'], input=req, text=True,
                           capture_output=True, timeout=180, check=True)
        errors = []
        for (name, folder, want, gap), reply in zip(jobs, p.stdout.splitlines(), strict=True):
            if reply == '0':
                if want != 'ok' or gap or V.observe(folder / 'gpu') != OK:
                    errors.append((name, reply))
            elif reply != '1' or (want == 'ok' and not gap):
                errors.append((name, reply))
        assert not errors, (errors, p.stderr[:512])
        print(opts, len(jobs), 'checked, known scope gaps', sum(j[3] for j in jobs))


if __name__ == '__main__':
    main()
