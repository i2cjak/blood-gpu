"""bench/gpu.sh check python3 tests/simd_division.py [--gpu build/blood-gpu] [--oracle]

Integer vector / and % in every shape of std.simd. A zero in any lane of the divisor traps division_by_zero, and the
smallest value by -1 traps integer_overflow for both operators, also inside @overflow(wrap). A zero in one lane comes
before an overflow in another. Works like simd_overflow.py, with the programs of tests/simd_division.
"""
import simd_overflow as S


def cases(elem, lanes):
    sign, bits = elem[0] == "i", int(elem[1:])
    lo, hi = (-(1 << bits - 1), (1 << bits - 1) - 1) if sign else (0, (1 << bits) - 1)
    pairs = [(hi, 1), (hi, 2), (hi, hi), (hi - 1, hi), (0, hi), (100, 7), (9, 0), (0, 0), (hi, 0)]
    pairs += [(lo, 1), (lo, 2), (lo, lo), (lo, hi), (lo, -1), (lo + 1, -1), (-100, 7), (100, -7), (-100, -7), (lo, 0)] if sign \
        else [(hi, hi - 5), (hi // 2 + 1, 2), (hi // 2 + 1, hi)]
    out = []
    for op in S.OPS:
        for a, b in pairs:
            trap = "division_by_zero" if not b else "integer_overflow" if sign and (a, b) == (lo, -1) else ""
            whole = 0 if trap else abs(a) // abs(b) * (1 if (a < 0) == (b < 0) else -1)
            want = 0 if trap else whole if op == "div" else a - whole * b
            for lane in sorted({0, lanes // 2 - 1, lanes // 2, lanes - 1}):
                out += [(op + how, a, b, lane, want, trap) for how in ("", "_set", "_wrap")]
    return out


if __name__ == "__main__":
    S.NAME, S.OPS, S.REST, S.cases = "simd_division", {"div": "/", "rem": "%"}, {"div": (6, 2, 3), "rem": (7, 4, 3)}, cases
    S.FILES = sorted((S.ROOT / "tests/simd_division").glob("*.blood"))
    S.main()
