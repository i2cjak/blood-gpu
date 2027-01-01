"""Verify structural type_id hash: 0 collisions on lo and hi independently,
differential parity against Blood (dev & release, exit+stdout+stderr) on
collision/fn/tuple pairs, and compilation-order independence on one --server.
Fixed expected values (42, empty stdout/stderr) for server_order, chain300,
and wrapped100 were verified against Blood 0.0.26 (#9278c48e) dev and release."""
import argparse
import hashlib
import subprocess as sp
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import verify as V  # noqa: E402

W = (1 << 64) - 1
LO_SEED = 0x6A09E667F3BCC908
HI_SEED = 0xBB67AE8584CAA73B
LO_MUL = 0xBF58476D1CE4E5B9
HI_MUL = 0x94D049BB133111EB
ARRAY_OF = 2
BYTE = 3


def mix(h: int, v: int, k: int) -> int:
    h = ((h ^ v) * k) & W
    h ^= h >> 32
    h = ((h ^ v) * k) & W
    h ^= h >> 32
    return h


def tid_array2(m: int, n: int, seed: int, k: int) -> int:
    h = seed
    for v in (ARRAY_OF | (2 << 32), m, ARRAY_OF | (2 << 32), n, BYTE | (1 << 32)):
        h = mix(h, v, k)
    return h or 1


def check_formula_collisions() -> None:
    for label, seed, k in (("lo", LO_SEED, LO_MUL), ("hi", HI_SEED, HI_MUL)):
        seen: dict[int, tuple[int, int]] = {}
        for m in range(1, 257):
            for n in range(1, 257):
                h = tid_array2(m, n, seed, k)
                if h in seen:
                    raise SystemExit(
                        f"type_id {label} collision: [[u8; {n}]; {m}] == [[u8; {seen[h][1]}]; {seen[h][0]}] ({h:016x})"
                    )
                seen[h] = (m, n)
    # Verify lo and hi are independent (never equal and XOR not constant).
    xors = set()
    for m, n in ((1, 1), (1, 2), (2, 4112), (2, 4115), (7, 13)):
        lo = tid_array2(m, n, LO_SEED, LO_MUL)
        hi = tid_array2(m, n, HI_SEED, HI_MUL)
        assert lo != hi, f"lo == hi for ({m}, {n})"
        xors.add(lo ^ hi)
    assert len(xors) == 5, f"lo ^ hi not independent: {xors}"
    print("formula: 0 collisions in 65536 pairs for lo alone and 65536 for hi alone")


SAME_PAIRS = [
    ("u8", "u8"),
    ("[[u8; 1]; 1]", "[[u8; 4112]; 2]"),
    ("[[u8; 2]; 1]", "[[u8; 4115]; 2]"),
    ("[[u8; 1]; 1]", "[[u8; 4111]; 2]"),
    ("fn([u8]) -> u8", "fn(mut [u8]) -> u8"),
    ("fn(Vec<u8>) -> u8", "fn(move Vec<u8>) -> u8"),
    ("fn([u8], mut [u8]) -> u8", "fn(mut [u8], [u8]) -> u8"),
    ("fn(u8) -> u8", "fn(u16) -> u8"),
    ("fn(u8) -> u8", "fn(u8) -> u16"),
    ("fn(mut [u8]) -> u8", "fn(mut [u8]) -> u8"),
    ("(u8, (u8, u8))", "((u8, u8), u8)"),
    ("(u8, u8, u8)", "(u8, (u8, u8))"),
]


def observe_full(bin_path: Path) -> tuple[int, bytes, bytes]:
    p = sp.run([str(bin_path)], capture_output=True, timeout=30)
    return p.returncode, p.stdout, p.stderr


def check_same_pairs(gpu: Path) -> None:
    lib = V.library()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as td:
        files = []
        for i, (a, b) in enumerate(SAME_PAIRS):
            d = Path(td, f"p{i}").resolve()
            d.mkdir()
            src = f"pub fn main() -> u8 {{ if std.mem.same_type<{a}, {b}>() {{ 1 }} else {{ 2 }} }}\n"
            files += V.package(d, {"main.blood": src.encode()})
        req = "".join(f"{f.parent / 'gpu'}\t{f}\n" for f in files)
        q = sp.run(
            [str(gpu), "--std", str(lib), "--server"],
            input=req,
            capture_output=True,
            text=True,
            timeout=120,
        )
        codes = [int(x) for x in q.stdout.split() if x.isdigit()]
        assert len(codes) == len(files), f"unexpected server output: {q.stdout!r} {q.stderr!r}"
        for (a, b), f, code in zip(SAME_PAIRS, files, codes, strict=True):
            assert code == 0, f"GPU refused ({a}, {b}): {q.stderr}"
            g = observe_full(f.parent / "gpu")
            for mode in ("dev", "release"):
                r = V.run(V.oracle(mode=mode), f.parent, False)
                assert r.returncode == 0, f"Blood ({mode}) refused ({a}, {b}): {r.stderr.decode()}"
                o = observe_full(f.parent / f"cpu_{mode}")
                assert g == o, f"mismatch for ({a}, {b}) mode={mode}: gpu={g} blood={o}"
    print(f"same_pairs: {len(SAME_PAIRS)}/{len(SAME_PAIRS)} match Blood dev and release")


def check_server_order(gpu: Path) -> None:
    """Compile target program on one --server in two opposite orders alongside
    programs that populate distinct composite types; verify identical ids & ELF."""
    lib = V.library()
    noise_a = (
        "struct NoiseA { a: u64, b: [u8; 7] }\n"
        "pub fn main() -> u8 {\n"
        "  if std.mem.same_type<Vec<NoiseA>, [(NoiseA, u16); 3]>() { 1 } else { 0 }\n"
        "}\n"
    )
    noise_b = (
        "struct NoiseB { x: (u32, bool), y: [i16; 5] }\n"
        "pub fn main() -> u8 {\n"
        "  if std.mem.same_type<Vec<NoiseB>, fn(mut [NoiseB]) -> u8>() { 1 } else { 0 }\n"
        "}\n"
    )
    target = (
        "struct LocalItem { k: u64 }\n"
        "fn hop<A: ?Discard, B: ?Discard>() -> bool { std.mem.same_type<A, B>() }\n"
        "pub fn main() -> u8 {\n"
        "  if !std.mem.same_type<Vec<u64>, Vec<u64>>() { return 1u8; }\n"
        "  if std.mem.same_type<Vec<u64>, Vec<LocalItem>>() { return 2u8; }\n"
        "  if !hop<Vec<u64>, Vec<u64>>() { return 3u8; }\n"
        "  if hop<Vec<u64>, Vec<LocalItem>>() { return 4u8; }\n"
        "  if !hop<Vec<LocalItem>, Vec<LocalItem>>() { return 5u8; }\n"
        "  if std.mem.same_type<Vec<u8>, Vec<u64>>() { return 6u8; }\n"
        "  42u8\n"
        "}\n"
    )
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as td:
        pkgs = {}
        for name, src in (("a", noise_a), ("b", noise_b), ("t", target)):
            d = Path(td, name).resolve()
            d.mkdir()
            pkgs[name] = V.package(d, {"main.blood": src.encode()})[0]
        digests = []
        outputs = []
        for idx, order in enumerate((("a", "b", "t"), ("t", "b", "a"), ("b", "t", "a"))):
            req = "".join(f"{pkgs[k].parent / f'gpu_{idx}'}\t{pkgs[k]}\n" for k in order)
            q = sp.run(
                [str(gpu), "--std", str(lib), "--server"],
                input=req,
                capture_output=True,
                text=True,
                timeout=120,
            )
            codes = [int(x) for x in q.stdout.split() if x.isdigit()]
            assert codes == [0, 0, 0], f"order {order} failed: {q.stdout!r} {q.stderr!r}"
            bin_path = pkgs["t"].parent / f"gpu_{idx}"
            digests.append(hashlib.sha256(bin_path.read_bytes()).hexdigest())
            res = observe_full(bin_path)
            assert res[0] == 42 and res[2] == b"", f"unexpected run result: {res}"
            outputs.append(res[1])
        assert len(set(digests)) == 1, f"ELF differs across server orders: {digests}"
        assert len(set(outputs)) == 1, f"type_id differs across server orders: {outputs}"
    print("server_order: 3/3 orders produce identical type_ids and byte-identical ELF")


def check_propagation_edge_cases(gpu: Path) -> None:
    """300-function chain forwarding layouts + typeIds, 100-function chain
    forwarding layouts + wrappedLayouts + typeIds, a cycle (a -> b -> a)
    where only one needs type_id, and a short 8-generic fn."""
    lib = V.library()
    # 1. 300-function chain forwarding layouts and typeIds.
    lines = [
        "fn leaf<T: ?Discard>() -> u64 {",
        "  let s = std.mem.size_of<T>();",
        "  let t: u64 = if std.mem.same_type<T, u64>() { 100u64 } else { 0u64 };",
        "  s + t",
        "}",
        "fn f0<T: ?Discard>() -> u64 { leaf<T>() }",
    ]
    for i in range(1, 300):
        lines.append(f"fn f{i}<T: ?Discard>() -> u64 {{ f{i - 1}<T>() }}")
    lines += [
        "pub fn main() -> u8 {",
        "  let a = f299<u64>();",
        "  let b = f299<u8>();",
        "  if a != 108u64 || b != 1u64 { return 1u8; }",
        "  42u8",
        "}",
    ]
    chain_src = "\n".join(lines) + "\n"

    # 2. 100-function chain forwarding all three properties (layouts + wrappedLayouts + typeIds).
    wlines = [
        "struct Wrap<T> { tag: u64, item: T }",
        "fn wleaf<T: ?Discard, W: ?Discard>() -> u64 {",
        "  let s = std.mem.size_of<W>();",
        "  let t: u64 = if std.mem.same_type<T, u64>() { 100u64 } else { 0u64 };",
        "  s + t",
        "}",
        "fn g0<T: ?Discard>() -> u64 { wleaf<T, Wrap<T>>() }",
    ]
    for i in range(1, 100):
        wlines.append(f"fn g{i}<T: ?Discard>() -> u64 {{ g{i - 1}<T>() }}")
    wlines += [
        "pub fn main() -> u8 {",
        "  let a = g99<u64>();",
        "  let b = g99<u8>();",
        "  if a != 116u64 || b != 16u64 { return 1u8; }",
        "  42u8",
        "}",
    ]
    wrapped_src = "\n".join(wlines) + "\n"

    # 3. Mutually recursive cycle (only cyc_b queries type_id).
    cycle_src = (
        "fn cyc_a<T: ?Discard>(n: u64) -> bool {\n"
        "  if n == 0u64 { false } else { cyc_b<T>(n - 1u64) }\n"
        "}\n"
        "fn cyc_b<T: ?Discard>(n: u64) -> bool {\n"
        "  if n == 0u64 { std.mem.same_type<T, u64>() } else { cyc_a<T>(n - 1u64) }\n"
        "}\n"
        "pub fn main() -> u8 {\n"
        "  if !cyc_a<u64>(5u64) || cyc_a<u32>(5u64) { return 1u8; }\n"
        "  if !cyc_b<u64>(4u64) || cyc_b<u8>(4u64) { return 2u8; }\n"
        "  42u8\n"
        "}\n"
    )

    # 4. Short function with 8 type parameters forwarding all three properties.
    short8_src = (
        "struct Box8<T> { k: u64, v: T }\n"
        "fn s8<A,B,C,D,E,F,G,H>() -> u64 {\n"
        "  std.mem.size_of<A>() + std.mem.size_of<Box8<B>>() + (if std.mem.same_type<H, u64>() { 1u64 } else { 0u64 })\n"
        "}\n"
        "fn w8<A,B,C,D,E,F,G,H>() -> u64 { s8<A,B,C,D,E,F,G,H>() }\n"
        "pub fn main() -> u8 {\n"
        "  let r1 = w8<u32, u8, u8, u8, u8, u8, u8, u64>();\n"
        "  let r2 = w8<u8, u64, u8, u8, u8, u8, u8, u16>();\n"
        "  if r1 != 21u64 || r2 != 17u64 { return 1u8; }\n"
        "  42u8\n"
        "}\n"
    )

    cases = [("chain300", chain_src), ("wrapped100", wrapped_src), ("cycle", cycle_src), ("short8", short8_src)]
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as td:
        files = []
        for name, src in cases:
            d = Path(td, name).resolve()
            d.mkdir()
            files += V.package(d, {"main.blood": src.encode()})
        req = "".join(f"{f.parent / 'gpu'}\t{f}\n" for f in files)
        q = sp.run(
            [str(gpu), "--std", str(lib), "--server"],
            input=req,
            capture_output=True,
            text=True,
            timeout=120,
        )
        codes = [int(x) for x in q.stdout.split() if x.isdigit()]
        assert codes == [0] * len(cases), f"propagation edge cases failed: {q.stdout!r} {q.stderr!r}"
        for (name, _), f in zip(cases, files, strict=True):
            g = observe_full(f.parent / "gpu")
            assert g == (42, b"", b""), f"{name} gpu={g}"
            if name in ("cycle", "short8"):
                for mode in ("dev", "release"):
                    r = V.run(V.oracle(mode=mode), f.parent, False)
                    assert r.returncode == 0, f"{name} blood({mode}) failed: {r.stderr.decode()}"
                    o = observe_full(f.parent / f"cpu_{mode}")
                    assert g == o, f"{name} mismatch ({mode}): gpu={g} blood={o}"
    print("propagation_edge_cases: 4/4 pass (300-fn chain, 100-fn wrapped chain, cycle, short8)")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=ROOT / "build/blood-gpu")
    args = ap.parse_args()
    check_formula_collisions()
    check_same_pairs(args.gpu.resolve())
    check_server_order(args.gpu.resolve())
    check_propagation_edge_cases(args.gpu.resolve())


if __name__ == "__main__":
    main()
