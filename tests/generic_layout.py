"""Compare hidden layout arguments with both upstream backends."""
from map_source import main

PREAMBLE = """
fn size<T>() -> u64 { std.mem.size_of<T>() }
fn forward<T>() -> u64 { size<T>() }
fn layout<A, B>() -> u64 {
    std.mem.size_of<B>() * 100 + std.mem.align_of<A>() * 10 + std.mem.align_of<B>()
}
fn bounded<T: std.Eq>(x: T, y: T) -> u64 {
    if x == y { std.mem.size_of<T>() } else { 0 }
}
"""
CHECKS = {
    "direct": "size<u8>() == 1 && size<u64>() == 8 && size<f32>() == 4",
    "forward": "forward<u32>() == 4 && forward<str>() == 24",
    "mixed": "layout<u16, u64>() == 828 && layout<u64, u8>() == 181",
    "array": "layout<[u16; 3], [u8; 5]>() == 521",
    "slice": "layout<[u8], [u16]>() == 1688",
    "trait": "bounded(2u32, 2u32) == 4 && bounded(3u8, 4u8) == 0",
}

if __name__ == "__main__":
    raise SystemExit(main({k: "if "+v+" { 42 } else { 1 }" for k, v in CHECKS.items()}, PREAMBLE))
