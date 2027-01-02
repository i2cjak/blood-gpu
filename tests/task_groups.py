"""Width-one all and race. The trace includes work after the first result."""
import race_ok as suite

RUN = {
    'all_pair': ('let (a, b) = all { say(40u8), say(2u8) }; a + b', b'40\n2\n'),
    'all_mixed': ('let (a, b, c) = all { true, say(40u8), 2u16, }; if a { b + c.to_u8() } else { 0u8 }', b'40\n'),
    'all_caught': ('try { let _ = all { say(1u8), bad(42u8)?, bad(3u8)?, say(4u8) }; 0u8 } catch { E { code } => code }', b'1\n42\n3\n4\n'),
    'all_never': ('try { all { fail E { code: 42u8 }, say(1u8) } } catch { E { code } => code }', b'1\n'),
    'scenario15': ('let target = 1u8; let _ = try { let _ = all { bad(target)?, bad(target)?, bad(target)?, bad(target)?, bad(target)?, } }; 42u8', b'1\n'*5),
    'race_success': ('try { race { say(42u8), bad(7u8)? } } catch { E { code } => code }', b'42\n7\n'),
    'race_failure': ('try { race { bad(42u8)?, say(3u8) } } catch { E { code } => code }', b'42\n3\n'),
    'race_never': ('try { race { fail E { code: 42u8 }, say(3u8) } } catch { E { code } => code }', b'3\n'),
    'nested': ('let (a,b) = all { race { 40u8, 0u8 }, race_ok { 2u8, 3u8 } }; a+b', b''),
}
REFUSE = {
    'all_one': ('let _ = all { 42u8 }; 42u8', 'syntax_error'),
    'race_one': ('race { 42u8 }', 'syntax_error'),
    'race_type': ('race { 42u8, true }', 'type_mismatch'),
    'race_error': ('race { 42u8, bad(3u8)? }', 'unhandled_failure'),
    'all_error': ('let _ = all { bad(3u8)?, 42u8 }; 42u8', 'unhandled_failure'),
    'all_write': ('let x = 1u8; let _ = all { { x = 42u8; x }, 42u8 }; x', 'worker_violation'),
}

# Match scenario15's three propagation sites per arm without an HTTP service.
CLIENT = """struct Reply { code: u8 }
fn get(target: u8) -> Reply fails { E } {
    if target == 0 { fail E { a: 0u8 } }
    Reply { code: target }
}
fn Reply.filter_status_ok(move r: Reply) -> Reply fails { E } {
    if r.code > 41 { fail E { a: r.code } }
    move r
}
fn Reply.text(move r: Reply) -> str fails { E } {
    if r.code == 1 { fail E { a: 1u8 } }
    "ok"
}
fn run(target: u8) -> u8 needs { std.tasks.Tasks } {
    let _ = try {
        let _ = all {
""" + "            get(target)?.filter_status_ok()?.text()?,\n" * 5 + """        }
    }
    target
}
"""
BOUNDARIES = {
    'chain': (CLIENT, 'run(42u8)', b''),
    'all_token': ('', 'scope { let t = std.tasks.scope_token(); let _ = all { t, 2u8 }; 42u8 }', 'view_escapes'),
    'all_live': ('', 'let h = H { n: 42u8 }; let _ = all { may(1u8)?, 2u8 }; eat(move h)', 'unhandled_failure'),
    'race_write': ('', 'let x = 1u8; race { { x = 42u8; x }, 42u8 }', 'worker_violation'),
}

if __name__ == '__main__':
    suite.main(RUN, REFUSE, BOUNDARIES)
