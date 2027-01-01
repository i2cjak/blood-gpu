#!/usr/bin/env python3
"""Closure capture and second-class closure escape tests."""
import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BIN = ROOT / "build" / "blood-gpu"

REJECT_CASES = {
    "fn_field": "struct S { f: fn(u8) -> u8 }\npub fn main() -> u8 { let k: u8 = 40\n let s = S { f: |x| x + k }\n (s.f)(2) }",
    "fn_enum": "enum E { A(fn(u8) -> u8) }\npub fn main() -> u8 { let k: u8 = 40\n let e = E.A(|x| x + k)\n match e { .A(f) => f(2) } }",
    "fn_tuple": "fn mk(k: u8) -> (u8, fn(u8) -> u8) { (1, |x| x + k) }\npub fn main() -> u8 { let t = mk(40)\n (t.1)(2) }",
    "fn_array": "pub fn main() -> u8 { let k: u8 = 40\n let a: [fn(u8) -> u8; 1] = [|x| x + k]\n (a[0])(2) }",
    "fn_option": "fn mk(k: u8) -> Option<fn(u8) -> u8> { Option.Some(|x| x + k) }\npub fn main() -> u8 { if mk(40) is .Some(f) { f(2) } else { 0 } }",
    "fn_ret": "fn mk(k: u8) -> fn(u8) -> u8 { |x| x + k }\npub fn main() -> u8 { mk(40)(2) }",
    "fn_assign": "fn id(x: u8) -> u8 { x }\npub fn main() -> u8 { let f: fn(u8) -> u8 = id\n let k: u8 = 40\n f = |x| x + k\n f(2) }",
    "fn_mut_param": "fn put(mut f: fn(u8) -> u8, k: u8) { f = |x| x + k }\nfn id(x: u8) -> u8 { x }\npub fn main() -> u8 { let f: fn(u8) -> u8 = id\n put(mut f, 40)\n f(2) }",
    "fn_param_handon": "fn keep(f: fn(u8) -> u8) -> fn(u8) -> u8 { f }\nfn mk(k: u8) -> fn(u8) -> u8 { keep(|x| x + k) }\npub fn main() -> u8 { mk(40)(2) }",
    "fn_gen_t": "fn apply<T>(x: T, f: fn(T) -> T) -> T { f(x) }\npub fn main() -> u8 { let k: u8 = 40\n apply(2u8, |x| x + k) }",
    "fn_nested_cap": "fn run(f: fn(u8) -> u8) -> u8 { f(2) }\nfn outer(g: u8 -> u8) -> u8 { run(|y| g(y)) }\npub fn main() -> u8 { let k: u8 = 40\n outer(|x| x + k) }",
    "clo_field": "struct S { f: u8 -> u8 }\npub fn main() -> u8 { 0 }",
    "clo_enum": "enum E { A(u8 -> u8) }\npub fn main() -> u8 { 0 }",
    "clo_tuple": "fn mk(f: u8 -> u8) -> u8 { let t = (1u8, f)\n (t.1)(2) }\npub fn main() -> u8 { mk(|x| x) }",
    "clo_array": "fn mk(f: u8 -> u8) -> u8 { let a = [f]\n (a[0])(2) }\npub fn main() -> u8 { mk(|x| x) }",
    "clo_option": "fn mk(f: u8 -> u8) -> u8 { let o = Option.Some(f)\n if o is .Some(g) { g(2) } else { 0 } }\npub fn main() -> u8 { mk(|x| x) }",
    "clo_ret": "fn mk(k: u8) -> u8 -> u8 { |x| x + k }\npub fn main() -> u8 { 0 }",
    "clo_let": "fn mk(f: u8 -> u8) -> u8 { let g = f\n g(2) }\npub fn main() -> u8 { mk(|x| x) }",
    "clo_let_ann": "pub fn main() -> u8 { let k: u8 = 40\n let f: u8 -> u8 = |x| x + k\n f(2) }",
    "clo_mut_param": "fn put(mut f: u8 -> u8, k: u8) { f = |x| x + k }\npub fn main() -> u8 { 0 }",
    "clo_gen_id": "fn id<T>(x: T) -> T { x }\nfn mk(f: u8 -> u8) -> u8 { id(f)(2) }\npub fn main() -> u8 { mk(|x| x) }",
    "clo_to_fn": "fn take(f: fn(u8) -> u8) -> u8 { f(2) }\nfn mk(f: u8 -> u8) -> u8 { take(f) }\npub fn main() -> u8 { mk(|x| x) }",
    "clo_ret_clo": "fn mk(f: u8 -> (u8 -> u8)) -> u8 { 0 }\npub fn main() -> u8 { 0 }",
}

STD_REJECT_CASES = {
    "fn_vec": "pub fn main() -> u8 { let k: u8 = 40\n let v: Vec<fn(u8) -> u8> = [|x| x + k]\n (v[0])(2) }",
    "fn_vec_push": "pub fn main() -> u8 { let k: u8 = 40\n let v: Vec<fn(u8) -> u8> = []\n v.push(|x| x + k)\n (v[0])(2) }",
    "clo_vec": "pub fn main() -> u8 { let v: Vec<u8 -> u8> = []\n 0 }",
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("bin", nargs="?", default=str(DEFAULT_BIN))
    args = ap.parse_args()
    gpu = args.bin
    std_dir = ROOT / "ref" / "blood" / "std"
    bad = 0
    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        for name, src in REJECT_CASES.items():
            p = td / f"{name}.blood"
            p.write_text(src)
            r = subprocess.run([gpu, "--check", str(p)], capture_output=True)
            if r.returncode == 0:
                print(f"FAIL expected reject: {name}")
                bad += 1
        for name, src in STD_REJECT_CASES.items():
            p = td / f"{name}.blood"
            p.write_text(src)
            r = subprocess.run([gpu, "--std", str(std_dir), "--check", str(p)], capture_output=True)
            if r.returncode == 0:
                print(f"FAIL expected reject (--std): {name}")
                bad += 1
    total = len(REJECT_CASES) + len(STD_REJECT_CASES)
    if bad:
        print(f"fn_capture: {total - bad}/{total} passed ({bad} failed)")
        sys.exit(1)
    print(f"fn_capture: {total}/{total} passed")


if __name__ == "__main__":
    main()
