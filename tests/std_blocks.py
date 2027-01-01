#!/usr/bin/env python3
"""The C blocks of std: realloc and calloc, and the length each block keeps for them.

Programs cannot name these functions, so a copy of the library with one more file calls them. With
--blood, Blood runs the same calls in both modes, except part 9, which C leaves undefined.
tests/std_blocks.py [--gpu BIN] [--blood]"""
import argparse, shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V

CHECK = """namespace std.rt;

priv fn check_fill(p: u64, from: u64, to: u64) {
    let i = from
    while i < to { rt_store_u8(p, i, ((i * 7 + 3) & 255).to_u8()); i += 1 }
}
priv fn check_kept(p: u64, to: u64) -> bool {
    let i: u64 = 0
    while i < to { if rt_load_u8(p, i) != ((i * 7 + 3) & 255).to_u8() { return false }; i += 1 }
    true
}
priv fn check_zero(p: u64, to: u64) -> bool {
    let i: u64 = 0
    while i < to { if rt_load_u8(p, i) != 0u8 { return false }; i += 1 }
    true
}
// Grows and shrinks one block, with a neighbour behind it that must stay as it is.
priv fn check_resize(first: u64, bytes: u64) -> u64 {
    check_fill(first, 0, bytes)
    let next = rt_alloc(64)
    check_fill(next, 0, 64)
    provide { std.rt.RtSys } {
        let more = std.rt.RtSys.realloc(first, bytes * 3 + 1)
        if more == 0 || (more & 15) != 0 { return 1 }
        if !check_kept(more, bytes) { return 2 }
        check_fill(more, bytes, bytes * 3 + 1)
        let less = std.rt.RtSys.realloc(more, bytes / 2 + 1)
        if less == 0 || !check_kept(less, bytes / 2 + 1) { return 3 }
        let again = std.rt.RtSys.realloc(less, bytes * 2)
        if again == 0 || !check_kept(again, bytes / 2 + 1) { return 4 }
    }
    if !check_kept(next, 64) { return 5 }
    0
}
pub fn std.mem.block_check(part: u64) -> u64 { check_part(part) }
priv fn check_part(part: u64) -> u64 {
    provide { std.rt.RtSys } {
        if part == 0 { return check_resize(rt_alloc(1000), 1000) }
        if part == 1 { return check_resize(rt_host_alloc_aligned(777, 16), 777) }
        if part == 2 {
            // Each after a block of an odd length, which must stay as it is.
            for align in [16u64, 64, 4096] {
                for odd in [1u64, 7, 13, 4095] {
                    let before = rt_alloc(odd)
                    check_fill(before, 0, odd)
                    let mem: u64 = 0
                    if std.rt.RtSys.posix_memalign(mut mem, align, 5001) != 0 || (mem & (align - 1)) != 0 { return 11 }
                    let step = check_resize(mem, 5001)
                    if step != 0 { return step }
                    if !check_kept(before, odd) { return 13 }
                }
            }
            return 0
        }
        if part == 3 { return check_resize(std.rt.RtSys.calloc(3, 41), 123) }
        if part == 4 {
            let p = std.rt.RtSys.realloc(0, 100)
            if p == 0 { return 1 }
            check_fill(p, 0, 100)
            if !check_kept(p, 100) { return 2 }
            if std.rt.RtSys.realloc(p, 0) != 0 { return 3 }
            return 0
        }
        if part == 5 {
            if std.rt.RtSys.calloc(4294967296, 4294967296) != 0 { return 1 }
            if std.rt.RtSys.calloc(3, 6148914691236517206) != 0 { return 2 }
            let none = std.rt.RtSys.calloc(0, 8)
            let empty = std.rt.RtSys.calloc(8, 0)
            if none == 0 || empty == 0 || none == empty { return 3 }
            return 0
        }
        if part == 6 {
            for n in 1u64..200 {
                let p = std.rt.RtSys.calloc(n, 13)
                if (p & 15) != 0 || !check_zero(p, n * 13) { return n }
                check_fill(p, 0, n * 13)
            }
            return 0
        }
        if part == 10 {
            // Far more than any machine can map. The old block stays as it is.
            let old = std.rt.RtSys.calloc(3, 41)
            check_fill(old, 0, 123)
            for n in [4611686018427387904u64, 9223372036854775807, 9223372036854775808, 18446744073709551615] {
                if std.rt.RtSys.calloc(1, n) != 0 || std.rt.RtSys.calloc(n / 8 + 1, 8) != 0 { return 1 }
                if std.rt.RtSys.realloc(0, n) != 0 || std.rt.RtSys.realloc(old, n) != 0 { return 2 }
                let mem: u64 = 77
                if std.rt.RtSys.posix_memalign(mut mem, 64, n) != 12 || mem != 77 { return 3 }
            }
            return if check_kept(old, 123) { 0 } else { 4 }
        }
        if part == 9 {
            // An address inside a block is not a block, so its length is not known.
            let p = rt_alloc(1000)
            return std.rt.RtSys.realloc(p + 64, 10)
        }
        // The heap budget of std counts one for each of these, and stops at its limit.
        let used = rt_state_get(STATE_HEAP_ALLOCS)
        rt_state_set(STATE_HEAP_DEADLINE, used + if part == 7 { 2 } else { 1 })
        let old = buf_alloc_zeroed_buf(10000, 1, 0)
        if !check_zero(old, 10000) { return 1 }
        check_fill(old, 0, 10000)
        let (grown, cap) = buf_grow_val(old, 10000, 10000, 1, 0)
        if cap <= 10000 || !check_kept(grown, 10000) { return 2 }
        if rt_state_get(STATE_HEAP_ALLOCS) != used + 2 { return 3 }
        0
    }
}
"""
# Old words of the heap come back to calloc, so it must clear them.
MAIN = """fn dirty() -> u64 {
    let n: u64 = 0
    for i in 0u64..200 { let s = "some text ${i} that fills the heap with bytes"; n += s.len() }
    n
}
fn main() -> u8 {
    if dirty() == 0 { return 99 }
    std.mem.block_check(%d).to_u8()
}
"""


def blood():
    """Blood takes a changed library as a member of a workspace. One program runs part 10 and then parts 0 to 8."""
    bad = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build", prefix="blocks_") as home:
        home = Path(home)
        shutil.copytree(V.library(), home / "std")
        (home / "std/rt/block_check.blood").write_text(CHECK)
        (home / "app").mkdir()
        (home / "workspace.blood").write_text('Workspace { members: ["std", "app"] }\n')
        (home / "app/package.blood").write_text('Package { name: "app", entry: "app.main" }\n')
        steps = "".join(f"    if std.mem.block_check({part}) != 0 {{ return {part + 1} }}\n" for part in (10, *range(9)))
        (home / "app/main.blood").write_text("namespace app\n" + MAIN.replace("    std.mem.block_check(%d).to_u8()\n", steps + "    0\n"))
        subprocess.run(["git", "init", "-q", str(home)], check=True)
        for step in (["load", "."], ["build", "--dev", "app.main", "-o", "dev"], ["build", "--release", "app.main", "-o", "release"]):
            subprocess.run([str(V.SHARED_ROOT / ".local/blood"), "--db", "st", *step], cwd=home, check=True, capture_output=True, timeout=300)
        for mode in ("dev", "release"):
            got = subprocess.run([str(home / mode)], capture_output=True, text=True, timeout=60)
            # The parts before it are right when only part 8 stops the program.
            right = got.returncode == 101 and "heap_budget_exceeded" in got.stderr
            print(f"Blood {mode}: {got.returncode} {got.stderr[:60].strip()}" + ("" if right else "  WRONG"))
            bad += not right
    return bad


def main():
    args = argparse.ArgumentParser()
    args.add_argument("--gpu", default=str(ROOT / "build/blood-gpu"))
    args.add_argument("--blood", action="store_true")
    args = args.parse_args()
    if args.blood:
        return blood() != 0
    gpu = str(Path(args.gpu).resolve())
    bad = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build", prefix="blocks_") as home:
        home = Path(home)
        shutil.copytree(V.library(), home / "std")
        (home / "std/rt/block_check.blood").write_text(CHECK)
        requests = []
        for part in range(11):
            (home / f"{part}.blood").write_text(MAIN % part)
            requests.append(f"{home}/{part}.out\t{home}/{part}.blood\n")
        ran = subprocess.run([gpu, "--std", str(home / "std"), "--server"], input="".join(requests), capture_output=True, text=True, timeout=300)
        for part in range(11):
            out = home / f"{part}.out"
            if not out.exists():
                print(f"part {part}: refused")
                bad += 1
                continue
            got = subprocess.run([str(out)], capture_output=True, text=True, timeout=60)
            trap = {8: "heap_budget_exceeded", 9: "blood trap"}.get(part)
            right = got.returncode != 0 and trap in got.stderr if trap else got.returncode == 0
            print(f"part {part}: {got.returncode} {got.stderr.strip()[:80]}" + ("" if right else "  WRONG"))
            bad += not right
        if bad:
            print(ran.stdout[-2000:], ran.stderr[-2000:])
    print(f"std_blocks: {11 - bad}/11 right")
    return bad != 0


if __name__ == "__main__":
    sys.exit(main())
