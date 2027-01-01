"""std.os.ktls_send_record and ktls_recv against a tracer that stands in for the tls module of the kernel.

The module needs root to load. So a plain socket carries the data, and the tracer checks the control bytes
that sendmsg gets and writes those that recvmsg would return. BINARY runs under the same tracer as the
program Blood makes, with --blood.
"""
import ctypes, os, signal, socket, struct, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

SOURCE = ROOT / 'tests/capability/ktls_records.blood'
libc = ctypes.CDLL(None, use_errno=True)
libc.ptrace.argtypes = [ctypes.c_long, ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p]
libc.ptrace.restype = ctypes.c_long
TRACEME, GETREGS, SYSCALL, SETOPTIONS = 0, 12, 24, 0x4200
CONTROL = struct.pack('<Qii', 17, 282, 2) + b'\x16'  # SOL_TLS, TLS_GET_RECORD_TYPE, handshake


def ptrace(what, pid, data=None):
    if libc.ptrace(what, pid, None, data) < 0:
        raise OSError(ctypes.get_errno(), f'ptrace {what}')


def run(program):
    """Returns the exit code, the control and data bytes of each sendmsg, and the number of recvmsg calls."""
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
    theirs.sendall(bytes([200, 0, 255, 7, 128]))
    pid = os.fork()
    if not pid:
        os.dup2(ours.fileno(), 0)
        ptrace(TRACEME, 0)
        os.execv(program, [str(program)])
    sent, received, inside = [], 0, False
    regs = (ctypes.c_ulonglong * 27)()
    os.waitpid(pid, 0)
    ptrace(SETOPTIONS, pid, 1 | 0x100000)  # TRACESYSGOOD, EXITKILL
    signal.alarm(20)
    give = None
    with open(f'/proc/{pid}/mem', 'r+b', buffering=0) as memory:
        def read(at, size):
            memory.seek(at)
            return memory.read(size)

        while True:
            ptrace(SYSCALL, pid, give)
            _, state = os.waitpid(pid, 0)
            if os.WIFEXITED(state):
                break
            if os.WIFSIGNALED(state):
                return -os.WTERMSIG(state), sent, received
            give = None
            if os.WSTOPSIG(state) != signal.SIGTRAP | 0x80:
                give = os.WSTOPSIG(state)
                continue
            inside = not inside
            ptrace(GETREGS, pid, ctypes.addressof(regs))
            number, message, result = regs[15], regs[13], ctypes.c_longlong(regs[10]).value
            if number == 46 and inside:
                _, _, iov, count, control, size, _ = struct.unpack('<QQQQQQQ', read(message, 56))
                assert count == 1
                base, length = struct.unpack('<QQ', read(iov, 16))
                sent.append((read(control, size), read(base, length)))
            elif number == 47 and not inside and result >= 0:
                received += 1
                control, size = struct.unpack('<QQ', read(message + 32, 16))
                assert size == 0, 'the socket itself has no control bytes'
                memory.seek(control)
                memory.write(CONTROL)
                memory.seek(message + 40)
                memory.write(struct.pack('<Q', 24))
    signal.alarm(0)
    return os.WEXITSTATUS(state), sent, received


def check(name, program):
    code, sent, received = run(program)
    want = struct.pack('<Qii', 17, 282, 1) + b'\x15' + bytes(7)  # TLS_SET_RECORD_TYPE, alert
    assert (code, sent, received) == (42, [(want, b'\x01\xff\x00')], 3), (name, code, sent, received)
    print(name, 'passed: 1 send, 3 receives, 1 refused receive')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir=ROOT / 'build') as folder:
        output = Path(folder) / 'program'
        if sys.argv[1] == '--blood':
            V.package(Path(folder), {'main.blood': SOURCE.read_bytes()})
            package = Path(folder) / 'package.blood'
            package.write_text(package.read_text().replace('Package {', 'Package { ffi: Ffi {},', 1))
            for mode, name in (('dev', 'cpu_dev'), ('release', 'cpu_release')):
                built = V.run(V.oracle(db=f'store_{mode}', mode=mode), folder, False)
                assert not built.returncode, built.stderr.decode(errors='replace')
                check('Blood --' + mode, Path(folder) / name)
        else:
            subprocess.run([sys.argv[1], '--std', str(V.library()), str(output), str(SOURCE)], check=True, timeout=120)
            check(sys.argv[1], output)
