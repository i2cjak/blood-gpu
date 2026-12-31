"""bench/gpu.sh check python3 tests/between_namespace_recovery.py [--gpu build/blood-gpu]

Verifies two library-loading invariants:
1. An unreadable top-level item in one library file does not drop the `namespace`
   directive at the top of the next library file.
2. Root-level `package.blood` and `workspace.blood` manifests are skipped by `--std`,
   while a nested `sub/package.blood` is still compiled.
"""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    gpu = V.resolve_cli_path(parser.parse_args().gpu)

    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        d = Path(tmp)
        lib = d / "lib"
        (lib / "sub").mkdir(parents=True)
        (lib / "package.blood").write_text('Package {\n    name: "t"\n}\n')
        (lib / "workspace.blood").write_text('Workspace {\n    members: []\n}\n')
        # Unreadable trailing item in a.blood must not swallow b.blood's `namespace lib;`
        (lib / "a.blood").write_text(
            "namespace other;\n"
            "pub fn ok_before() -> u64 { 1 }\n"
            "BogusManifest { key: 123 }\n"
        )
        (lib / "b.blood").write_text(
            "namespace lib;\n"
            "priv fn secret() -> u64 { 30 }\n"
        )
        (lib / "c.blood").write_text(
            "namespace lib;\n"
            "pub fn read_secret() -> u64 { secret() }\n"
        )
        (lib / "sub" / "package.blood").write_text(
            "namespace sub;\n"
            "pub fn nested_val() -> u64 { 12 }\n"
        )
        main_blood = d / "main.blood"
        main_blood.write_text(
            "fn main() -> u8 {\n"
            "    (lib.read_secret() + sub.nested_val()).to_u8()\n"
            "}\n"
        )
        out = d / "prog"
        log = d / "lib.log"
        env = dict(**subprocess.os.environ, BLOOD_LIBRARY_LOG=str(log))
        r = subprocess.run([gpu, "--std", lib, out, main_blood], capture_output=True, text=True, env=env, timeout=60)
        if r.returncode != 0:
            sys.exit(f"compile failed ({r.returncode}): {r.stderr}\nlib.log:\n{log.read_text() if log.exists() else ''}")
        rc, stdout, stderr = V.observe(out)
        if rc != 42:
            sys.exit(f"expected exit 42, got {rc} (stdout={stdout!r}, stderr={stderr!r})")
        log_text = log.read_text()
        if "package.blood" in log_text or "workspace.blood" in log_text:
            sys.exit(f"root manifest was not skipped:\n{log_text}")
        print("between_namespace_recovery: PASS (exit=42, root manifests skipped, nested sub/package.blood loaded)")


if __name__ == "__main__":
    main()
