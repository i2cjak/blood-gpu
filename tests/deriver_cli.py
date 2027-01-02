"""Real cli.Command definitions from bwc, bhash and btoml.

python3 tests/deriver_cli.py --blood-only
bench/gpu.sh check python3 tests/deriver_cli.py --gpu build/blood-gpu
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess as sp
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V

# Keep private fields, attributes and enum variants exactly as upstream wrote them.
# The declarations in each app form one contiguous group ending at Cli.
def declarations(app):
    source = (V.library().parent / "apps" / app / "main.blood").read_text()
    first = "GlobalOpts" if app == "btoml" else "Cli"
    start = source.index("priv struct " + first + " {")
    start = source.rindex("@derive(cli.Command", 0, start)
    end = source.index("\n}", source.index("priv struct Cli {", start)) + 2
    return source[start:end] + "\n"


# Check both ways to construct the spec, independently of parsing argv.
SHAPE = {
    "bwc": 's.cmds.len() == 1 && s.args.len() == 5 && s.args[0].field == "lines" && s.args[4].field == "max_line_length"',
    "bhash": 's.cmds.len() == 1 && s.args.len() == 6 && s.args[0].field == "algorithm" && s.args[5].field == "quiet"',
    "btoml": 's.cmds.len() == 5 && s.args.len() == 27 && s.args[0].field == "toml" && s.cmds[1].name == "" && s.cmds[2].name == "fmt" && s.cmds[4].name == "del"',
}

# Each wrong argv must raise Usage.Error with code 2. Record which operation
# refused it, so a failed match cannot stand in for a failed conversion.
DECODE = {
    "bwc": """
    if c.lines && c.words && c.max_line_length && !c.bytes && !c.chars { 1 }
    else if c.bytes && c.chars && !c.words && !c.lines && !c.max_line_length { 2 }
    else { 0 }
""",
    "bhash": """
    if c.algorithm.len() == 2 && c.algorithm[0] == "sha256" && c.algorithm[1] == "blake3" && c.quiet { 1 }
    else if c.sha256 && c.check && c.tag && !c.blake3 && !c.quiet && c.algorithm.len() == 0 { 2 }
    else { 0 }
""",
    "btoml": """
    match c.cmd {
        .Run { get, string, files, .. } => if string && get == .Some("x") && files.len() == 1 { 1 } else { 0 },
        .Fmt { indent, sort_keys, .. } => {
            if indent == 2 && !sort_keys { 2 }
            else if indent == 4 && sort_keys && c.global.toml == .Some("1.1") { 3 }
            else { 0 }
        },
        _ => 0,
    }
""",
}

CASES = {
    "bwc": [('"-lw", "--max-line-length"', 1), ('"-cm"', 2),
            ('"--unknown"', 12), ('"--words=yes"', 12)],
    "bhash": [('"-a", "sha256", "--algorithm=blake3", "-q"', 1),
              ('"--sha256", "-c", "--tag"', 2), ('"-a"', 12), ('"--bad"', 12)],
    "btoml": [('"--raw", "--get", "x", "input.toml"', 1), ('"fmt"', 2),
              ('"--toml", "1.0", "--toml=1.1", "fmt", "--indent=4", "--sort-keys"', 3),
              ('"fmt", "--indent", "many"', 22), ('"fmt", "--indent=-1"', 22),
              ('"fmt", "--indent=18446744073709551616"', 22), ('"fmt", "--indent"', 12), ('"--bad"', 12)],
}


def programs():
    for app, shape in SHAPE.items():
        cli = declarations(app)
        for operation, init in (
            ("describe", f'let s = cli.describe<Cli>("{app}")'),
            ("spec", f'let s = cli.root("{app}", "")\n    cli.Command.spec<Cli>(mut s, cli.ROOT_CMD)'),
        ):
            yield f"{app}_{operation}", cli + f"""
pub fn main() -> u8 {{
    {init}
    if {shape} && s.cmds[0].name == "{app}" {{ 42 }} else {{ 1 }}
}}
"""
        checks = "\n".join(f"    if read([{argv}]) != {expected} {{ return {i} }}"
                           for i, (argv, expected) in enumerate(CASES[app], 1))
        yield f"{app}_decode", cli + f"""
fn read(args: Vec<str>) -> u8 {{
    let m = try {{ cli.matches(cli.describe<Cli>("{app}"), args)? }} catch {{
        cli.Usage {{ code, kind, .. }} => return if kind is .Error {{ 10u8 + code }} else {{ 0u8 }},
    }}
    let c = try {{ cli.Command.decode<Cli>(m, cli.ROOT_CMD)? }} catch {{
        cli.Usage {{ code, kind, .. }} => return if kind is .Error {{ 20u8 + code }} else {{ 0u8 }},
    }}
{DECODE[app]}}}

pub fn main() -> u8 {{
{checks}
    42
}}
"""


def oracle(folder):
    outcomes = []
    for mode in ("dev", "release"):
        result = V.run(V.oracle(db="db_" + mode, mode=mode), folder, False)
        if result.returncode:
            outcomes.append((mode, "build failed", (result.stderr + result.stdout)[:600]))
        else:
            outcomes.append(V.observe(folder / ("cpu_" + mode)))
    return outcomes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--blood-only", action="store_true")
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=V.BUILD) as temp:
        folders = {}
        for name, source in programs():
            folder = Path(temp) / name
            V.package(folder, {"main.blood": source.encode()})
            folders[name] = folder

        answers = {}
        with ThreadPoolExecutor(3) as pool:
            for name, (dev, release) in zip(folders, pool.map(oracle, folders.values()), strict=True):
                if dev != release or dev != (42, b"", b""):
                    print(f"{name} Blood dev {dev!r} release {release!r}", flush=True)
                    if dev == release and name.endswith("_decode") and isinstance(dev[0], int):
                        cases = CASES[name.removesuffix("_decode")]
                        if 1 <= dev[0] <= len(cases):
                            print("Unexpected decode for", cases[dev[0] - 1][0])
                else:
                    answers[name] = dev
        print(f"Blood dev and release {len(answers)}/{len(folders)}", flush=True)
        if len(answers) != len(folders):
            return 1
        if args.blood_only:
            return 0

        requests = "".join(f"{d / 'gpu'}\t{d / 'main.blood'}\n" for d in folders.values())
        with V.gpu_lock(True):
            server = sp.run([V.resolve_cli_path(args.gpu), "--std", V.library(), "--server"],
                            input=requests, text=True, capture_output=True, timeout=120)
        codes = server.stdout.splitlines()
        if server.returncode or len(codes) != len(folders) or any(c not in ("0", "1") for c in codes):
            sys.exit(f"server exited {server.returncode}, replies {codes!r}, {server.stderr[:800]}")
        errors = iter(line for line in server.stderr.splitlines() if "at byte" in line)
        passed = 0
        for (name, folder), code in zip(folders.items(), codes, strict=True):
            got = V.observe(folder / "gpu") if code == "0" else next(errors, "refused")
            if got == answers[name]:
                passed += 1
            else:
                print(f"{name} Blood {answers[name]!r} GPU {got!r}")
        print(f"GPU {passed}/{len(folders)}")
        return int(passed != len(folders))


if __name__ == "__main__":
    sys.exit(main())
