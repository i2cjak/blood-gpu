#!/usr/bin/env python3
"""Cross-library overlap of impls, and 1,000 impls of one trait for the same outer type."""
import argparse, os, subprocess, sys, tempfile

def run_group(gpu, label, lib_src, app_cases):
    os.makedirs("build", exist_ok=True)
    with tempfile.TemporaryDirectory(dir="build") as td:
        libd = os.path.join(td, "lib")
        appd = os.path.join(td, "app")
        os.makedirs(libd)
        os.makedirs(appd)
        with open(os.path.join(libd, "lib.blood"), "w") as f:
            f.write(lib_src)
        srv = subprocess.Popen(
            [gpu, "--std", libd, "--server"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            for cname, src, want in app_cases:
                p = os.path.join(appd, f"{cname}.blood")
                out = os.path.join(appd, f"{cname}.out")
                with open(p, "w") as f:
                    f.write(src)
                srv.stdin.write(f"{out}\t{p}\n")
                srv.stdin.flush()
                rc = int(srv.stdout.readline().strip())
                if rc == 0:
                    rr = subprocess.run([out], capture_output=True)
                    got = f"ACCEPT rc={rr.returncode}"
                else:
                    got = "REJECT"
                if got != want:
                    sys.exit(f"FAIL {label}/{cname}: got={got} want={want}")
                print(f"PASS {label}/{cname} ({got})")
        finally:
            srv.stdin.close()
            srv.wait(timeout=10)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", default="build/blood-gpu")
    args = ap.parse_args()
    gpu = os.path.abspath(args.gpu)

    run_group(gpu, "kept_concrete_user_generic", """
pub trait LTag { fn mark(a: Self) -> u64; }
impl LTag for Option<u8> { fn mark(_a: Self) -> u64 { 10u64 } }
""", [
        ("unused", "impl<T> LTag for Option<T> { fn mark(_a: Self) -> u64 { 20u64 } }\npub fn main() -> u8 { 0u8 }\n", "ACCEPT rc=0"),
        ("call_generic_only", "impl<T> LTag for Option<T> { fn mark(_a: Self) -> u64 { 20u64 } }\npub fn main() -> u8 { Option.Some(1u64).mark().to_u8() }\n", "REJECT"),
        ("call_both", "impl<T> LTag for Option<T> { fn mark(_a: Self) -> u64 { 20u64 } }\npub fn main() -> u8 { Option.Some(1u8).mark().to_u8() }\n", "REJECT"),
        ("clean_followup", "pub fn main() -> u8 { Option.Some(1u8).mark().to_u8() }\n", "ACCEPT rc=10"),
    ])

    run_group(gpu, "kept_generic_user_concrete", """
pub trait LTag { fn mark(a: Self) -> u64; }
impl<T> LTag for Option<T> { fn mark(_a: Self) -> u64 { 20u64 } }
pub trait MTag { fn tag(a: Self) -> u64; }
impl<T> MTag for Option<T> { fn tag(_a: Self) -> u64 { 30u64 } }
""", [
        ("unused", "impl LTag for Option<u8> { fn mark(_a: Self) -> u64 { 10u64 } }\npub fn main() -> u8 { 0u8 }\n", "ACCEPT rc=0"),
        ("call_generic_only", "impl LTag for Option<u8> { fn mark(_a: Self) -> u64 { 10u64 } }\npub fn main() -> u8 { Option.Some(1u64).mark().to_u8() }\n", "REJECT"),
        ("call_both", "impl LTag for Option<u8> { fn mark(_a: Self) -> u64 { 10u64 } }\npub fn main() -> u8 { Option.Some(1u8).mark().to_u8() }\n", "REJECT"),
        ("overlap_other_calls_first", "impl MTag for Option<u8> { fn tag(_a: Self) -> u64 { 40u64 } }\npub fn main() -> u8 { Option.Some(1u64).mark().to_u8() }\n", "ACCEPT rc=20"),
        ("clean_followup", "pub fn main() -> u8 { Option.Some(1u64).mark().to_u8() }\n", "ACCEPT rc=20"),
    ])

    app1000 = "\n".join([
        f"struct A{i} {{ v: u64 }}\nimpl LTag for Option<A{i}> {{ fn mark(_a: Self) -> u64 {{ {i+1}u64 }} }}"
        for i in range(1000)
    ])
    run_group(gpu, "1000_app_vs_1_kept_gen", """
pub trait LTag { fn mark(a: Self) -> u64; }
impl<T> LTag for Option<T> { fn mark(_a: Self) -> u64 { 7u64 } }
""", [
        ("unused", app1000 + "\npub fn main() -> u8 { 0u8 }\n", "ACCEPT rc=0"),
        ("call_kept", app1000 + "\npub fn main() -> u8 { Option.Some(1u64).mark().to_u8() }\n", "REJECT"),
        ("clean_followup", "pub fn main() -> u8 { Option.Some(1u64).mark().to_u8() }\n", "ACCEPT rc=7"),
    ])

    lib1000 = "pub trait LTag { fn mark(a: Self) -> u64; }\n" + "\n".join([
        f"pub struct K{i} {{ pub v: u64 }}\nimpl LTag for Option<K{i}> {{ fn mark(_a: Self) -> u64 {{ {(i%200)+1}u64 }} }}"
        for i in range(1000)
    ])
    run_group(gpu, "1_app_gen_vs_1000_kept", lib1000, [
        ("unused", "impl<T> LTag for Option<T> { fn mark(_a: Self) -> u64 { 9u64 } }\npub fn main() -> u8 { 0u8 }\n", "ACCEPT rc=0"),
        ("call_kept_0", "impl<T> LTag for Option<T> { fn mark(_a: Self) -> u64 { 9u64 } }\npub fn main() -> u8 { Option.Some(K0 { v: 1u64 }).mark().to_u8() }\n", "REJECT"),
        ("call_kept_999", "impl<T> LTag for Option<T> { fn mark(_a: Self) -> u64 { 9u64 } }\npub fn main() -> u8 { Option.Some(K999 { v: 1u64 }).mark().to_u8() }\n", "REJECT"),
        ("call_other", "impl<T> LTag for Option<T> { fn mark(_a: Self) -> u64 { 9u64 } }\npub fn main() -> u8 { Option.Some(1u64).mark().to_u8() }\n", "REJECT"),
        ("clean_followup", "pub fn main() -> u8 { Option.Some(K0 { v: 1u64 }).mark().to_u8() }\n", "ACCEPT rc=1"),
    ])
    print("PASS 17/17 cross-library impl unify checks")

if __name__ == "__main__":
    main()
