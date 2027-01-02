"""bench/gpu.sh check python3 tests/between_namespace_recovery.py [--gpu build/blood-gpu]

Verifies three library-loading invariants:
1. An unreadable top-level item in one library file does not drop the `namespace`
   directive at the top of the next library file.
2. Root-level `package.blood` and `workspace.blood` manifests are skipped by `--std`,
   while a nested `sub/package.blood` is still compiled.
3. Nor is the directive lost behind an item that is refused before its end is known, wherever that item stands in its
   file. The items around it stay in their own namespace, and nothing but the refused items is reported.
"""
import argparse
import re
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V


# name: files of a library, the errors it may report, as file:line. The missing body of the first is reported where it
# was looked for, at the next item.
LOST = {
    "last item": ({
        "a.blood": "namespace blood;\npub struct G { n: u32 }\nimpl bind.Pack for G;\n",
    }, {"b.blood:2"}),
    "detached derive": ({
        "a.blood": "namespace blood;\npub struct G { n: u32 }\n@derive impl bind.Pack for G;\n",
    }, {"a.blood:3"}),
    "middle of a file": ({
        "a.blood": "namespace blood;\npub struct G { n: u32 }\n@derive impl bind.Pack for G;\npub fn four() -> u32 { 4 }\n",
        "d.blood": "namespace other;\npub fn four(g: blood.G) -> u32 { blood.four() + g.n }\n",
    }, {"a.blood:3"}),
    "two in a row": ({
        "a.blood": "namespace blood;\npub struct G { n: u32 }\n@derive impl bind.Pack for G;\n@derive impl bind.Show for G;\n",
    }, {"a.blood:3", "a.blood:4"}),
    "two namespaces in one file": ({
        "a.blood": "namespace blood;\npub struct G { n: u32 }\n@derive impl bind.Pack for G;\nnamespace late;\npub fn one() -> u32 { 1 }\n",
        "d.blood": "namespace other;\npub fn two() -> u32 { late.one() + 1 }\n",
    }, {"a.blood:3"}),
    "no name": ({
        "a.blood": "namespace blood;\npub fn good() -> u32 { 1 }\npub fn (x: u32) -> u32 { x }\n",
    }, {"a.blood:3"}),
}
USERS = {
    "b.blood": "namespace compiler\npub fn six() -> u32 { 6 }\npub struct Two { n: u32 }\n",
    "c.blood": "namespace app\npub fn use_it() -> u32 { compiler.six() }\npub fn use_two(t: compiler.Two) -> u32 { t.n }\n",
}


def lost(gpu, d):
    bad = 0
    for name, (files, allowed) in LOST.items():
        lib = d / name.replace(" ", "_")
        lib.mkdir()
        for file, text in {**USERS, **files}.items():
            (lib / file).write_text(text)
        main_blood, out, log = d / "user.blood", d / "user", d / "user.log"
        main_blood.write_text("fn main() -> u8 { (app.use_it() * 7).to_u8() }\n")
        out.unlink(missing_ok=True)
        log.write_text("")
        r = subprocess.run([gpu, "--std", lib, out, main_blood], capture_output=True, text=True,
                           env=dict(subprocess.os.environ, BLOOD_LIBRARY_LOG=str(log)), timeout=60)
        seen = set(re.findall(r"(\w+\.blood:\d+)", log.read_text()))
        rc = V.observe(out)[0] if r.returncode == 0 else r.stderr.strip()
        good = rc == 42 and seen == allowed
        bad += not good
        print(f"{'ok  ' if good else 'FAIL'} {name}: {rc}, reported {sorted(seen)}, should be {sorted(allowed)}")
    return bad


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
        if bad := lost(gpu, d):
            sys.exit(f"{bad} of {len(LOST)} libraries lose a namespace")


if __name__ == "__main__":
    main()
