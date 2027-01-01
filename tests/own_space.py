"""The ownership pass asks for larger arrays when a short function follows many views. Run under
bench/gpu.sh check with a compiler path as the first argument."""
from pathlib import Path
import os
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

SMALL = "pub fn main() -> u8 { 7 }\n"


def chain(links):
    """Each slice shows the one before and everything behind it, so the items grow with the square."""
    body = "".join(f" let x{i} = x{i-1}[0..x{i-1}.len]\n" for i in range(1, links))
    return f"fn chain(a: [u64]) -> u64 {{ let x0 = a[0..a.len]\n{body} x{links-1}.len }}\n"


MAIN = "pub fn main() -> u8 { chain([1, 2, 3, 4, 5, 6, 7]).to_u8() }\n"


def run(gpu, folder, programs, lib=None):
    """programs: name, text, error or None, and the retries of the ownership pass."""
    src, exe, log = folder/"main.blood", folder/"out", folder/"log"
    with log.open("w") as stream, sp.Popen([gpu, *(["--std", lib] if lib else []), "--server"], stdin=sp.PIPE,
            stdout=sp.PIPE, stderr=stream, text=True, env=dict(os.environ, BLOOD_ARENA_LOG="1")) as server:
        for name, text, error, retries in programs:
            src.write_text(text)
            start = log.stat().st_size
            print(exe, src, sep="\t", file=server.stdin, flush=True)
            reply, lines = server.stdout.readline(), log.read_bytes()[start:].decode().splitlines()
            assert reply == ("1\n" if error else "0\n"), (name, reply, lines)
            assert sum(line.startswith("retry owning:") for line in lines) == retries, (name, lines)
            if error:
                assert lines[-1].startswith(error+" at byte "), (name, lines)
            else:
                assert V.observe(exe) == (7, b"", b""), name
            print("ok", name, lines)
        server.stdin.close()


def main():
    gpu = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else V.DEFAULT_GPU
    moved = "struct Box { x: u8 }\nfn eat(move a: Box) {}\nfn twice(move a: Box) { eat(move a)\n eat(move a) }\n"
    with tempfile.TemporaryDirectory(dir=ROOT/"build") as tmp:
        folder = Path(tmp)
        run(gpu, folder, [
            ("short", chain(4)+MAIN, None, 0),
            ("once", chain(80)+MAIN, None, 1),
            ("small after it", SMALL, None, 0),
            ("twice", chain(500)+MAIN, None, 2),
            # The second enlargement would take more than all retries of a compile may.
            ("too much", chain(800)+MAIN, "arena or nesting limit", 1),
            # An error that the program really has is reported, not the lack of space.
            ("moved", moved+chain(80)+MAIN, "use of a moved value", 0),
            ("once again", chain(80)+MAIN, None, 1)])
        lib = folder/"std"
        lib.mkdir()
        (lib/"chain.blood").write_text("pub "+chain(80))
        run(gpu, folder, [("library", MAIN, None, 0)], lib)


if __name__ == "__main__":
    main()
