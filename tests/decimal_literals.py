"""Compare 6,000 f32/f64 and 2,000 f16 literal bit patterns. Run via bench/gpu.sh check python3 tests/decimal_literals.py."""
import argparse
from decimal import Decimal, localcontext
from pathlib import Path
import math
import random
import struct
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V


def literals():
    rng = random.Random(1701)
    with localcontext() as ctx:
        ctx.prec = 1200
        for i in range(2000):
            fmt, integer, limit, exponent = (("f", "I", 0x7f7fffff, 128) if i % 2
                                              else ("d", "Q", 0x7fefffffffffffff, 1024))

            def value(bits):
                if bits > limit:
                    return Decimal(2) ** exponent
                return Decimal(struct.unpack(">" + fmt, struct.pack(">" + integer, bits))[0])

            # Include the zero/subnormal boundary, the transition to normals,
            # the finite side of f32 overflow and a spread of ordinary midpoints.
            normal = 1 << (23 if i % 2 else 52)
            edges = [0, 1, normal - 1, normal]
            if fmt == "f":
                edges.extend([limit - 1, limit])
            k = i // 6
            bits = edges[k] if k < len(edges) else rng.randrange(limit if fmt == "f" else 0x47e0000000000000)
            mid = (value(bits) + value(bits + 1)) / 2
            digits = rng.randint(17, 60)
            scale = mid.adjusted() - digits + 1
            center = mid.scaleb(-scale).to_integral_value()
            coeff = str(int(center) + (i // 2) % 3 - 1)
            # Stay below overflow even after rounding to an intermediate f64.
            if bits == limit:
                coeff = str(int(center) - (1 + (i // 2) % 3) * 10 ** (digits - 15))
            if i % 5 == 0:
                coeff = coeff[:5] + "_" + coeff[5:]
            yield ("-" if rng.randrange(2) else "") + coeff[0] + "." + coeff[1:] + f"e{mid.adjusted()}"


def half_literals():
    # The original batch includes values outside f16 range. Give the fourth
    # column its own midpoints, including f64 ties one half-ulp above them.
    rng = random.Random(1702)
    with localcontext() as ctx:
        ctx.prec = 120
        for i in range(2000):
            edges = [0, 1, 1023, 1024, 0x3c00, 0x7bfe]
            k = i // 6
            bits = edges[k] if k < len(edges) else rng.randrange(0x7bff)
            lo, hi = (Decimal(struct.unpack(">e", struct.pack(">H", b))[0])
                      for b in (bits, bits + 1))
            mid = (lo + hi) / 2
            if i % 6 >= 3:
                # Position the decimal tail at the boundary where rounding
                # to f64 first can change the final f16 result.
                mid += Decimal(math.ulp(float(mid))) / 2
            step = Decimal(1).scaleb(mid.adjusted() - rng.randint(16, 59))
            x = mid.quantize(step) + (i % 3 - 1) * step
            yield format(-x if i % 2 else x, "e")


def program(batch):
    effects = "needs { std.sys.Stdio } fails { std.sys.IoError }"
    lines = [f"fn emit(a: f64, b: f32, c: f32, d: f16) {effects} {{",
             r'    std.sys.Stdio.write_out("${a.to_bits()} ${b.to_bits()} ${c.to_bits()} ${d.to_bits()}\n")?', "}"]
    calls = []
    for start in range(0, len(batch), 10):
        lines.append(f"fn part{start}() {effects} {{")
        for x, half in batch[start:start + 10]:
            lines.append(f"    emit({x}, {x}f32, {x}, {half})?")
        lines.append("}")
        calls.append(f"    part{start}()?")
    return "\n".join([*lines, f"pub fn main() -> u8 {effects} {{", *calls, "    0", "}\n"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)
    cases = list(zip(literals(), half_literals(), strict=True))
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        for start in range(0, len(cases), 250):
            batch = cases[start:start + 250]
            folder = Path(tmp, str(start))
            V.package(folder, {"main.blood": program(batch).encode()})
            for mode in ("dev", "release", "gpu"):
                cmd = [gpu, "gpu", "main.blood"] if mode == "gpu" else V.oracle(mode=mode)
                proc = V.run(cmd, folder, False)
                if proc.returncode:
                    sys.exit(f"{start} {mode} refused: {proc.stderr[:600]}")
                rc, out, err = V.observe(folder / ("gpu" if mode == "gpu" else f"cpu_{mode}"))
                rows = out.splitlines()
                if rc or err or len(rows) != len(batch):
                    sys.exit(f"{start} {mode}: exit {rc}, {len(rows)} rows, {err[:200]}")
                if mode == "dev":
                    expected = rows
                for i, (a, b) in enumerate(zip(expected, rows)):
                    if a != b:
                        sys.exit(f"{start+i} {batch[i]}: dev {a}, {mode} {b}")
            print(f"{start + len(batch)} rows matched in all four contexts", flush=True)


if __name__ == "__main__":
    main()
