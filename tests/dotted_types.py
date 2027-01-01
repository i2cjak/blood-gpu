"""Run with bench/gpu.sh check python3 tests/dotted_types.py --gpu build/blood-gpu.

Check the same programs with Blood in both build modes and check mode.
Every accepted program returns 42. Keep rejected programs isolated so a
duplicate cannot hide a visibility or method resolution error.
"""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import verify as V


def fixture(file):
    return (ROOT / "tests" / file).read_text()


CASES = [
    ("dotted_nested", True, fixture("language/dotted_nested.blood")),
    ("method_dotted", True,
     fixture("language/dotted_method.blood")),
    ("dotted_generic", True,
     fixture("language/dotted_generic.blood")),
    ("slot_key", True,
     fixture("with_std/dotted_slot_key.blood")),
    ("bare", True,
     'struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("parent", True,
     'struct M { Key: u64 }\n'
     'struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("parent_enum", False,
     fixture("language/reject/dotted_parent_enum.blood")),
    ("priv", True,
     fixture("language/dotted_priv.blood")),
    ("ns_priv", True,
     'namespace app\n'
     'priv struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("ns", True,
     'namespace app\n'
     'struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("read", True,
     'struct M.Key { word: u64 }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.word.to_u8() }\n'),
    ("static", True,
     'struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; M.Key.raw(k).to_u8() }\n'),
    ("local", True,
     'struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let M = 2u64; let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("field", True,
     fixture("language/dotted_field.blood")),
    ("same_leaf", True,
     fixture("language/dotted_same_leaf.blood")),
    ("outer_method", True,
     fixture("language/dotted_outer_method.blood")),
    ("triple", True,
     fixture("language/dotted_triple.blood")),
    ("qualified", True,
     'struct abc.M.Key { word: u64 }\n'
     'fn abc.M.Key.raw(k: abc.M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: abc.M.Key = abc.M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("enum", True,
     'enum M.Key { A(u8), B }\n'
     'pub fn main() -> u8 { let k: M.Key = .A(42); match k { .A(x) => x, .B => 1 } }\n'),
    ("enum_full", True,
     'enum M.Key { A(u8), B }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key.A(42); match k { .A(x) => x, .B => 1 } }\n'),
    ("enum_pat", True,
     'enum M.Key { A(u8), B }\n'
     'pub fn main() -> u8 { let k: M.Key = .A(42); match k { M.Key.A(x) => x, M.Key.B => 1 } }\n'),
    ("enum_method", True,
     fixture("language/dotted_enum_method.blood")),
    ("collision_dup", False,
     fixture("language/reject/dotted_collision_dup.blood")),
    ("collision_fn", False,
     fixture("language/reject/dotted_collision_fn.blood")),
    ("collision_enum", False,
     'struct M.Key { word: u64 }\n'
     'enum M.Key { A }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.word.to_u8() }\n'),
    ("collision_fn_first", False,
     fixture("language/reject/dotted_collision_fn_first.blood")),
    ("files_pub", True,
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'pub struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("files_method_pub", True,
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'pub struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("same_ns_pub", True,
     'namespace app\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace app\n'
     'pub struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("files_priv", False,
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'priv struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("files_method_priv", False,
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'pub struct M.Key { word: u64 }\n'
     'priv fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("same_ns_priv", False,
     'namespace app\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace app\n'
     'priv struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("files_implicit", True,
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("files_method_implicit", True,
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'pub struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("same_ns_implicit", True,
     'namespace app\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace app\n'
     'struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("module", True,
     fixture("multi/dotted_module/main.blood"),
     fixture("multi/dotted_module/lib.blood")),
    ("module_collision", False,
     'struct M.Key { word: u64 }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.word.to_u8() }\n',
     'namespace M\n'
     'pub struct Key { word: u64 }\n'),
    ("module_beside", True,
     'struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace M\n'
     'pub fn one() -> u8 { 1 }\n'),
    ("namespace_path", True,
     fixture("multi/dotted_namespace_path/main.blood"),
     fixture("multi/dotted_namespace_path/lib.blood")),
    ("import_box.M.Key", False,
     'import box.M.Key\n'
     'pub fn main() -> u8 { let k: Key = Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace box\n'
     'pub struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("use_box.M.Key", False,
     'use box.M.Key\n'
     'pub fn main() -> u8 { let k: Key = Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace box\n'
     'pub struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("import_box.M.Key_as_Key", False,
     'import box.M.Key as Key\n'
     'pub fn main() -> u8 { let k: Key = Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace box\n'
     'pub struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("import_box", False,
     'import box\n'
     'pub fn main() -> u8 { let k: Key = Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace box\n'
     'pub struct M.Key { word: u64 }\n'
     'pub fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("deconstruct", True,
     fixture("language/dotted_deconstruct.blood")),
    ("wrong_deconstruct", False,
     fixture("language/reject/dotted_wrong_deconstruct.blood")),
    ("wrong_pat", False,
     fixture("language/reject/dotted_wrong_pat.blood")),
    ("other_parent", True,
     'enum M { Alt }\n'
     'struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("wrong_method", False,
     fixture("language/reject/dotted_wrong_method.blood")),
    ("extension", False,
     'namespace app\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'struct M.Key { word: u64 }\n'),
    ("otherns", False,
     'namespace app\n'
     'fn M.Key.raw(k: box.M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: box.M.Key = box.M.Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace box\n'
     'struct M.Key { word: u64 }\n'),
    ("ns_type", True,
     'namespace M\n'
     'struct Key { word: u64 }\n'
     'fn Key.raw(k: Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("ns_upper", True,
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.word.to_u8() }\n',
     'namespace M\n'
     'struct Key { word: u64 }\n'),
    ("enum_conflict", False,
     fixture("language/reject/dotted_enum_conflict.blood")),
    ("fn_variant", False,
     fixture("language/reject/dotted_fn_variant.blood")),
    ("parent_fn", True,
     'fn M() -> u8 {1}\n'
     'struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("type_only", True,
     'struct M.Key { word: u64 }\n'
     'pub fn main() -> u8 { let k = M.Key {word:42}; k.word.to_u8() }\n'),
    ("prefix_priv", True,
     'priv struct M {word:u8}\n'
     'struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n'),
    ("same_mixed", True,
     'pub fn main() -> u8 { let k: M.Key = M.Key {word:42}; k.raw().to_u8() }\n',
     'struct M.Key { word: u64 }\n'
     'namespace M\n'
     'fn Key.raw(k: Key) -> u64 { k.word }\n'),
    ("priv_field", False,
     fixture("language/reject/dotted_priv_field.blood")),
    ("priv_of", True,
     fixture("language/dotted_priv_of.blood")),
    ("priv_parent", True,
     fixture("language/dotted_priv_parent.blood")),
    ("priv_upper", False,
     'pub fn main() -> u8 { let k: M.Key = M.Key { word: 42 }; k.raw().to_u8() }\n',
     'namespace M\n'
     'priv struct Key {word:u64}\n'
     'pub fn Key.raw(k:Key)->u64 {k.word}\n'),
    ("priv_local", False,
     'namespace M\n'
     'pub fn main() -> u8 { let k: Key = Key { word: 42 }; k.raw().to_u8() }\n',
     'priv struct M.Key { word: u64 }\n'
     'fn M.Key.raw(k: M.Key) -> u64 { k.word }\n'),
    ("ext_key", False,
     fixture("language/reject/dotted_ext_key.blood")),
    ("ns_ext", True,
     'struct M.Key { word: u64 }\n'
     'namespace M\n'
     'fn Key.raw(k: Key) -> u64 { k.word }\n'
     'pub fn main() -> u8 { let k: Key = Key { word: 42 }; k.raw().to_u8() }\n'),
    ("main_ns", True,
     'struct M.Key { word: u64 }\n'
     'namespace M\n'
     'pub fn main() -> u8 { let k: Key = Key {word:42}; k.word.to_u8() }\n'),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", type=Path, default=V.DEFAULT_GPU)
    gpu = parser.parse_args().gpu.resolve()
    failures = []
    with tempfile.TemporaryDirectory(dir=V.BUILD) as tmp:
        batches = {False: [], True: []}
        for name, accepted, *sources in CASES:
            folder = Path(tmp, name).resolve()
            folder.mkdir()
            files = V.package(folder, dict(zip(("main.blood", "lib.blood"), (s.encode() for s in sources))))
            for mode in ("dev", "release", "check"):
                args = [V.CPU, "--db", "store", "check"] if mode == "check" else V.oracle(mode=mode)
                result = V.run(args, folder, False)
                if (result.returncode == 0) != accepted or result.returncode < 0:
                    raise RuntimeError((name, mode, result.stderr))
                if accepted and mode != "check" and V.observe(folder / ("cpu_" + mode)) != (42, b"", b""):
                    raise RuntimeError((name, mode))
            batches[name == "slot_key"].append((name, accepted, files))
        for std, batch in batches.items():
            requests = []
            for name, accepted, files in batch:
                for target in (files[0].parent / "gpu", "--check"):
                    requests.append("\t".join(map(str, (target, *files))) + "\n")
            flags = ["--std", V.library()] if std else []
            proc = subprocess.run([gpu, *flags, "--server"], input="".join(requests),
                                  capture_output=True, timeout=180, text=True, check=True)
            codes = proc.stdout.splitlines()
            if len(codes) != len(requests):
                raise RuntimeError(proc.stderr)
            for i, (name, accepted, files) in enumerate(batch):
                pair = codes[2*i:2*i+2]
                if pair != (["0", "0"] if accepted else ["1", "1"]):
                    failures.append((name, pair))
                elif accepted and V.observe(files[0].parent / "gpu") != (42, b"", b""):
                    failures.append((name, "wrong value"))
    if failures:
        raise SystemExit(str(failures))
    print(f"dotted types: {len(CASES)} programs agree in build and check")


if __name__ == "__main__":
    main()
