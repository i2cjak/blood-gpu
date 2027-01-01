"""Run with bench/gpu.sh check python3 tests/raw_slices.py --gpu BIN.

Exercise the Windows request and undo snapshot copies on a Linux host.
Replace the OS entry points in a temporary library, retaining the real copy
helpers, snapshot publication, and packed input calls. No worker is started.
"""
import argparse
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V
import raw_sources

WRITE = """
pub fn std.os.term_win_exit_write_bounded(req: u64, buf: [u8]) -> u64 {
    let ptr = rt_slice_ptr(buf)
    twx_fill_wreq_buf(req, false, ptr, buf.len)
}
"""
UNDO = """
priv fn term_win_exit_set_undo(base: u64, buf: [u8]) -> i32 {
    let ptr = rt_slice_ptr(buf)
    twx_set_undo_publish(base, 31u32, ptr, buf.len)
}
"""
PROBE = """
priv fn check_saved(base: u64, off: u64) -> bool {
    rt_load_u8(base, off) == 255 && rt_load_u8(base, off + 1) == 0 &&
        rt_load_u8(base, off + 2) == 128
}
pub fn std.check_saved_bytes() -> u8 {
    if std.probe_io() != 42 { return 8 }
    if std.probe_arena() != 42 { return 11 }
    if check_packed_bytes() != 42 { return 7 }
    let req = rt_alloc(TWX_WREQ_STRIDE)
    let base = rt_alloc(TWX_OFF_SNAPS + 2 * TWX_SNAP_STRIDE)
    twx_store(base + TWX_OFF_STATE, TWX_ARMED)
    twx_store(base + TWX_OFF_SNAP_SLOT, TWX_SNAP_0)
    twx_snap_write_initial(base, 0, 0, 0, 0, 0, 0)
    let src: [u8; 5] = [7, 255, 0, 128, 99]
    if std.os.term_win_exit_write_bounded(req, src[1..4]) != 3 { return 1 }
    if term_win_exit_set_undo(base, src[1..4]) != 0 { return 2 }
    src[1] = 1
    src[2] = 2
    src[3] = 3
    if src[1] != 1 || src[2] != 2 || src[3] != 3 { return 3 }
    if rt_load_u64(req, TWX_WREQ_LEN) != 3 || !check_saved(req, TWX_WREQ_BUF) { return 4 }
    if twx_load(base + TWX_OFF_SNAP_SLOT) != TWX_SNAP_1 { return 5 }
    let snap = twx_snap_at(base, 1)
    if rt_load_u64(snap, TWX_SNAP_UNDO_LEN) != 3 || !check_saved(snap, TWX_SNAP_UNDO) { return 6 }
    42
}
"""


# stdout is a socket, stderr is a pipe. Decline terminal ownership to force
# term_write_once to use the normal pipe path.
IO = """
priv layer ProbeBridge: std.os.TermExitBridge {
    fn enter_raw(_a: i32, _b: i32) -> i32 { 0i32 }
    fn abort_enter() -> i32 { 0i32 }
    fn write_owned_once(_fd: i32, _buf: [u8]) -> (i64, i32) { (0i64, 0i32) }
    fn read_owned_once(_fd: i32, mut _buf: [u8]) -> (i64, i32) { (0i64, 0i32) }
}
pub fn std.probe_io() -> u8 {
    provide { std.os.Libc, ProbeBridge } {
        let a: [u8; 6] = [9, 255, 0, 128, 17, 8]
        let fd = std.os.wrap_borrowed_fd(1i32)
        let n = std.os.send_vectored2(fd, a[1..3], a[3..5]) ?? return 8
        if n != 4 { return 9 }
        if std.os.term_write_once(2i32, a[1..5]) != 4i64 { return 10 }
        42
    }
}
"""
ARENA = """
pub fn std.probe_arena() -> u8 {
    provide { std.mem.Arena } {
        let a: [u8; 5] = [9, 255, 1, 128, 9]
        let addr = ffi_cstr_arena_bytes(a[1..4])
        a[2] = 77
        let ok = rt_load_u8(addr, 0) == 255 && rt_load_u8(addr, 1) == 1 &&
            rt_load_u8(addr, 2) == 128 && rt_load_u8(addr, 3) == 0
        if ok { 42 } else { 11 }
    }
}
"""


def observe(exe):
    reader, writer = socket.socketpair()
    with reader, writer:
        result = subprocess.run([exe], stdout=writer, stderr=subprocess.PIPE, timeout=10)
        writer.close()
        reader.settimeout(2)
        with reader.makefile('rb') as channel:
            return result.returncode, channel.read(), result.stderr


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpu', type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        root = Path(tmp).resolve()
        raw_sources.check(V.library())
        lib = shutil.copytree(V.library(), root / 'std')
        with (lib / 'os/fd.blood').open('a') as out:
            out.write(IO)
        cstr = lib / 'rt/cstr.blood'
        # Isolate the inline path. The guarded path needs region_slice_new.
        text = cstr.read_text()
        start = text.index('    let (cbase, csize, shift)', text.index('priv fn ffi_cstr_arena_raw('))
        end = text.index('    ffi_cstr_inline_raw(p, n)', start)
        # The GPU runtime has no initial arena. Keep the actual header,
        # terminator and byte copy but back this one allocation with rt_alloc.
        text = text[:start] + text[end:]
        alloc = 'arena_alloc(rt_state_get(STATE_ARENA_WM), FFI_CSTR_HDR_BYTES + n + 1u64, 8u64, false, 0u64)'
        assert text.count(alloc) == 1
        cstr.write_text(text.replace(alloc, 'rt_alloc(FFI_CSTR_HDR_BYTES + n + 1u64)') + ARENA)
        win = lib / 'rt/term_exit/win_exit.blood'
        win.with_name("win_exit_tests.blood").unlink()  # Uses the replaced OS signatures.
        text = win.read_text().replace('///', '//')
        for start, replacement in [('pub fn std.os.term_win_exit_write_bounded', WRITE),
                                   ('pub fn std.os.term_win_exit_set_undo', ''),
                                   ('priv fn term_win_exit_set_undo', UNDO)]:
            text, n = re.subn('^' + re.escape(start) + r'\(.*?^}', replacement, text, flags=re.M | re.S)
            assert n == 1, start
        # Call the runtime-only equality function from inside std too.
        eq = (Path(__file__).parent / 'with_std/raw_bytes.blood').read_text()
        eq = eq[eq.index('pub fn main()'):].replace('pub fn main()', 'priv fn check_packed_bytes()')
        win.write_text(text + PROBE + eq)
        (root / 'workspace.blood').write_text('Workspace { members: ["std", "app"] }\n')
        app = root / 'app'
        app.mkdir()
        (app / 'package.blood').write_text('Package { name: "app", entry: "app.main" }\n')
        src = app / 'main.blood'
        src.write_text('namespace app\npub fn main() -> u8 { std.check_saved_bytes() }\n')
        db = str(root / 'store')
        result = V.run([V.CPU, '--db', db, 'load', '.'], root, False)
        assert not result.returncode, result.stderr[:1200]
        for mode in ('dev', 'release'):
            result = V.run(V.oracle('app.main', db, mode), root, False)
            assert not result.returncode, result.stderr[:1200]
            expected = observe(root / ('cpu_' + mode))
            assert expected == (42, b'\xff\0\x80\x11', b'\xff\0\x80\x11'), (mode, expected)
        exe = root / 'probe'
        subprocess.run([gpu, '--std', lib, exe, src], timeout=120, check=True)
        got = observe(exe)
        assert got == expected, got
        print('Socket, pipe, inline C string, equality, Windows request and undo snapshot match both Blood modes')


if __name__ == '__main__':
    main()
