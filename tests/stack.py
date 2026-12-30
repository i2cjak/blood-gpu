"""Exercise recursion boundaries on a single resident compiler, including recovery."""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V


def probes():
    # The root block and leaf consume two levels. Each if adds expr+block.
    # Left-associative sums nest in the AST without nesting parser calls.
    for name, limit, expression in [
        ("parens", 38, lambda n: "(" * n + "7" + ")" * n),
        ("calls", 38, lambda n: "keep(" * n + "7" + ")" * n),
        ("branches", 19, lambda n: "if true { " * n + "7" + " } else { 0 }" * n),
        ("sum", 62, lambda n: "7" + " + 0" * n),
        ("mixed", 26, lambda n: "if true { " * 18 + "7" + " + 0" * n + " } else { 0 }" * 18),
    ]:
        for depth in [limit, limit + 1, 256]:
            yield f"{name}-{depth}", expression(depth), depth <= limit
    yield "recovery", "7", True


def check(gpu, folder):
    # Cross the 1280-declaration dispatch threshold. Keep the deep function
    # in the first warp alongside live lanes for the packed case.
    padding = "".join(f"fn pad{i}() -> u8 {{ 0 }}\n" for i in range(1280))
    requests, cases = [], []
    for mode, suffix in [("single", ""), ("packed", padding)]:
        for label, expr, required in probes():
            out = folder / f"{mode}-{label}"
            src = out.with_suffix(".blood")
            src.write_text(f"pub fn main() -> u8 {{ {expr} }}\nfn keep(x: u8) -> u8 {{ x }}\n" + suffix)
            requests.append(f"{out}\t{src}\n")
            cases.append((out, required))

    result = subprocess.run([gpu, "--server"], input="".join(requests), text=True,
                            capture_output=True, timeout=60)
    replies = result.stdout.splitlines()
    if result.returncode or len(replies) != len(cases):
        pending = cases[min(len(replies), len(cases)-1)][0].name
        sys.exit(f"stack: server exit {result.returncode}, {len(replies)}/{len(cases)} replies "
                 f"near {pending}: {result.stderr[-600:]}")
    diagnostics = iter(result.stderr.splitlines())
    rejected = 0
    for (out, required), reply in zip(cases, replies):
        if reply == "1":
            msg = next(diagnostics, "")
            if required or out.exists() or not re.fullmatch(r"arena or nesting limit at byte [0-9]+", msg):
                sys.exit(f"stack: unexpected rejection or output for {out.name}: {msg}")
            rejected += 1
            continue
        if reply != "0" or not out.is_file():
            sys.exit(f"stack: {out.name} failed to publish (reply {reply!r})")
        run = subprocess.run([out], capture_output=True, timeout=5)
        if run.returncode != 7 or run.stdout or run.stderr:
            sys.exit(f"stack: wrong result for {out.name}: {run}")
    if list(diagnostics):
        sys.exit(f"stack: unexpected diagnostics: {result.stderr[-600:]}")
    print(f"stack: {len(cases)} requests, {rejected} clean limit rejections, both recovery probes passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    args = parser.parse_args()
    with V.gpu_lock(True), tempfile.TemporaryDirectory(dir=V.BUILD) as temp:
        check(V.resolve_cli_path(args.gpu), Path(temp))
