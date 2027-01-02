#!/usr/bin/env python3
"""Exhaustive Upstream Blood Parity Matrix & Automated Dashboard for blood-gpu.

Catalogs every upstream file and package across:
  - ref/blood/skills/blood/examples/  (standalone tutorial & skill examples)
  - ref/blood/examples/               (example packages + individual files)
  - ref/blood/apps/                   (real-world CLI app packages + individual files)
  - ref/blood/std/                    (standard library modules + stdlib tests)
  - ref/blood/compiler/               (self-hosted compiler sources + compiler tests)

Runs every unit through `blood-gpu --server` (serialized via `.local/gpu.lock`),
classifies the exact first missing feature from byte offset + source context,
performs differential runtime verification against `.local/blood 0.0.26` on every
GPU-compiled executable (and oracle checks on standalone examples), and emits
machine-readable JSON (`docs/parity.json`) + Markdown dashboard (`docs/parity.md`).
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import datetime as dt
import fcntl
import json
import os
from pathlib import Path
import re
import select
import subprocess as sp
import sys
import tempfile
import time
from typing import Any


WORK_ROOT = Path(__file__).resolve().parents[1]


def detect_repo_root() -> Path:
    try:
        out = sp.check_output(
            ["git", "rev-parse", "--git-common-dir"],
            cwd=WORK_ROOT,
            text=True,
            stderr=sp.DEVNULL,
        ).strip()
        common = Path(out)
        if not common.is_absolute():
            common = (WORK_ROOT / common).resolve()
        return common.parent
    except Exception:
        return WORK_ROOT


REPO_ROOT = detect_repo_root()
REF_BLOOD = REPO_ROOT / "ref" / "blood"
CPU_BIN = REPO_ROOT / ".local" / "blood"
GPU_LOCK = REPO_ROOT / ".local" / "gpu.lock"
BUILD_DIR = WORK_ROOT / "build" if (WORK_ROOT / "build").exists() else REPO_ROOT / "build"
DEFAULT_GPU = (
    WORK_ROOT / "build" / "blood-gpu"
    if (WORK_ROOT / "build" / "blood-gpu").exists()
    else REPO_ROOT / "build" / "blood-gpu"
)

for _env_name, _sub in dict(
    TMPDIR="tmp",
    BLOOD_CACHE_DIR="cache/blood",
    XDG_CACHE_HOME="cache",
    CUDA_CACHE_PATH="cuda",
).items():
    _p = REPO_ROOT / ".local" / _sub
    _p.mkdir(parents=True, exist_ok=True)
    os.environ[_env_name] = str(_p)

ERR_AT_BYTE_RE = re.compile(r"^(.+?)\s+at byte\s+(\d+)\s*$")
TRAP_RE = re.compile(rb"blood trap:\s*([a-z0-9_]+)")
TOKEN_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*|@[A-Za-z_][A-Za-z0-9_]*|0[xXbBoO][0-9A-Fa-f_]+|\d[\d_]*(?:\.[\d_]+)?[a-zA-Z0-9_]*|//|/\*|\*/|->|=>|::|\.\.|==|!=|<=|>=|&&|\|\||\+=|-=|[^\s]")

NARROW_OR_FLOAT_TYPES = {
    "u16", "u32", "i8", "i16", "i32", "f32", "f64", "usize", "isize", "char", "u128", "i128",
}
STD_GENERIC_TYPES = {
    "Vec", "Option", "Result", "Map", "HashMap", "BTreeMap", "Set", "Slice",
    "Bytes", "Arena", "Box", "Ptr", "String", "Buf", "Span", "Range",
}

FEATURE_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("namespace", re.compile(r"(?m)^\s*namespace\b")),
    ("attributes_at", re.compile(r"(?m)^\s*@[A-Za-z_]")),
    ("const_item", re.compile(r"(?m)^\s*(?:pub\s+|priv\s+)?const\b")),
    ("type_alias", re.compile(r"(?m)^\s*(?:pub\s+|priv\s+)?type\b")),
    ("interface_trait", re.compile(r"(?m)^\s*(?:pub\s+|priv\s+)?(?:interface|trait)\b")),
    ("impl_block", re.compile(r"(?m)^\s*(?:pub\s+|priv\s+)?impl\b")),
    ("test_block", re.compile(r'(?m)^\s*test\s+"')),
    ("priv_visibility", re.compile(r"\bpriv\s+(?:fn|struct|enum|const|type|service|layer)\b")),
    ("mut_keyword", re.compile(r"\bmut\b")),
    ("defer_errdefer", re.compile(r"\b(?:defer|errdefer)\b")),
    ("fails_try_qmark", re.compile(r"\bfails\b|\bfail\s+|\?\s*(?:[\n;,)\]}]|$)")),
    ("needs_provide", re.compile(r"\b(?:needs|provide)\s*\{")),
    ("generics_angle", re.compile(r"\b(?:fn|struct|enum|impl|type)\s+[A-Za-z_][A-Za-z0-9_]*\s*<")),
    ("std_qualified_ref", re.compile(r"\bstd\.[A-Za-z_]")),
    ("extern_ffi", re.compile(r"\bextern\b|@extern\b|@ffi\b")),
    ("unsafe_keyword", re.compile(r"\bunsafe\b")),
    ("comptime", re.compile(r"\bcomptime\b")),
    ("float_types", re.compile(r"\b(?:f32|f64)\b")),
    ("narrow_int_types", re.compile(r"\b(?:u16|u32|i8|i16|i32|usize|isize|u128|i128)\b")),
    ("string_interp", re.compile(r'"[^"\n]*\$(?:\{|[A-Za-z_])')),
    ("match_expr", re.compile(r"\bmatch\b")),
    ("for_loop", re.compile(r"\bfor\b")),
    ("while_loop", re.compile(r"\bwhile\b")),
    ("import_use", re.compile(r"(?m)^\s*(?:import|use)\b")),
]


def is_test_file(path: Path) -> bool:
    stem = path.stem.lower()
    return (
        stem.endswith("_tests")
        or stem.endswith("_test")
        or stem == "tests"
        or "tests" in path.parts
        or "std_tests" in path.parts
    )


def scan_features(text: str) -> list[str]:
    return [name for name, pat in FEATURE_PATTERNS if pat.search(text)]


def locate_byte(sources: list[tuple[str, bytes]], byte_pos: int) -> tuple[str, int, int, str, str]:
    """Map concatenated byte offset (with '\\n' joiner like compiler.cu) to (file, line, col, line_text, token)."""
    offset = 0
    for rel, data in sources:
        span = len(data) + 1  # compiler.cu appends '\n' after each file
        if byte_pos < offset + span or rel == sources[-1][0]:
            local = max(0, min(byte_pos - offset, len(data)))
            prefix = data[:local]
            line_no = prefix.count(b"\n") + 1
            line_start = prefix.rfind(b"\n") + 1
            line_end = data.find(b"\n", local)
            if line_end < 0:
                line_end = len(data)
            col_no = (local - line_start) + 1
            line_text = data[line_start:line_end].decode("utf-8", errors="replace").rstrip("\r")
            tail = data[local : min(len(data), local + 80)].decode("utf-8", errors="replace")
            m = TOKEN_RE.match(tail.lstrip(" \t"))
            tok = m.group(0) if m else tail[:16].strip()
            return rel, line_no, col_no, line_text, tok
        offset += span
    return "", 1, 1, "", ""


def classify_blocker(err_line: str, sources: list[tuple[str, bytes]]) -> dict[str, Any]:
    """Parse blood-gpu stderr line and classify the exact first missing feature."""
    err_line = err_line.strip()
    if not err_line:
        return dict(
            err_kind="unknown_empty_error",
            blocker="unknown_empty_error",
            byte_pos=-1,
            file=sources[0][0] if sources else "",
            line=0,
            col=0,
            token="",
            snippet="",
        )

    if "input limit" in err_line.lower() or "128 mib" in err_line.lower() or "4 mib" in err_line.lower():
        return dict(
            err_kind="input_limit",
            blocker="size_limit_128mib" if "128" in err_line else "size_limit_input",
            byte_pos=-1,
            file=sources[0][0] if sources else "",
            line=0,
            col=0,
            token="",
            snippet=err_line,
        )
    if "out of memory" in err_line.lower() or "cudaerror" in err_line.lower():
        return dict(
            err_kind="gpu_oom",
            blocker="gpu_oom",
            byte_pos=-1,
            file=sources[0][0] if sources else "",
            line=0,
            col=0,
            token="",
            snippet=err_line,
        )

    m = ERR_AT_BYTE_RE.match(err_line)
    if not m:
        return dict(
            err_kind=err_line[:64],
            blocker=f"runtime_or_io:{err_line[:40]}",
            byte_pos=-1,
            file=sources[0][0] if sources else "",
            line=0,
            col=0,
            token="",
            snippet=err_line,
        )

    err_kind = m.group(1).strip()
    byte_pos = int(m.group(2))
    rel, line_no, col_no, line_text, tok = locate_byte(sources, byte_pos)
    stripped = line_text.strip()
    blocker = err_kind

    if err_kind == "invalid or missing main":
        combined = b"\n".join(d for _, d in sources)
        if re.search(rb'(?m)^\s*test\s+"', combined):
            blocker = "test_only_no_main"
        else:
            blocker = "library_no_main"
    elif err_kind == "unsupported item or item limit":
        if stripped.startswith("namespace "):
            if tok == ";":
                blocker = "item:namespace_semicolon"
            elif tok == ".":
                blocker = "item:namespace_dotted"
            else:
                blocker = "item:namespace"
        elif tok.startswith("@") or stripped.startswith("@"):
            blocker = f"attr:{tok}" if tok.startswith("@") else "attr_directive"
        elif stripped.startswith(("pub const ", "priv const ", "const ")):
            blocker = "item:const"
        elif stripped.startswith(("pub type ", "priv type ", "type ")):
            blocker = "item:type"
        elif stripped.startswith(("pub interface ", "priv interface ", "interface ", "pub trait ", "trait ")):
            blocker = "item:interface"
        elif stripped.startswith(("pub impl ", "priv impl ", "impl ")):
            blocker = "item:impl"
        elif stripped.startswith(("pub extern ", "priv extern ", "extern ")):
            blocker = "item:extern"
        elif stripped.startswith("priv "):
            blocker = "item:priv"
        elif stripped.startswith('test "'):
            blocker = "item:test"
        elif tok in ("namespace", "use", "import", "const", "type", "impl", "trait", "interface", "test", "extern", "static", "macro", "priv", "pub"):
            blocker = f"item:{tok}"
        elif tok:
            blocker = f"unsupported_item:{tok}"
        else:
            blocker = "unsupported_item_or_limit"
    elif err_kind == "unterminated literal or invalid byte":
        if "/*" in line_text or "*/" in line_text:
            blocker = "lexer:block_comment"
        elif "'" in line_text:
            blocker = "lexer:char_literal"
        elif '"""' in line_text or 'r"' in line_text or 'b"' in line_text:
            blocker = "lexer:raw_or_multiline_string"
        elif any(ord(ch) >= 128 for ch in line_text):
            blocker = "lexer:utf8_non_ascii"
        else:
            blocker = "lexer:unterminated_or_invalid_byte"
    elif err_kind == "unbalanced delimiter":
        if "/*" in line_text or "'" in line_text or "$" in line_text:
            blocker = "lexer:delim_in_literal_or_comment"
        else:
            blocker = "lexer:unbalanced_delimiter"
    elif err_kind == "syntax":
        if tok.startswith("@"):
            blocker = f"syntax:attr:{tok}"
        elif tok in ("mut", "priv", "const", "type", "defer", "errdefer", "try", "fail", "fails", "needs", "provide", "impl", "interface", "trait", "test", "extern", "unsafe", "comptime", "as", "where", "in", "match", "for", "while", "namespace", "use", "import"):
            blocker = f"syntax:{tok}"
        elif tok in ("?", "=>", "::", "..", "->", "|"):
            if tok == ".." and ("..=" in line_text or "..." in line_text):
                blocker = "lexer:range_eq_or_ellipsis"
            else:
                blocker = f"syntax:op:{tok}"
        elif tok in (".", "<", ">", "(", ")", "{", "}", "[", "]", ":", ";", ","):
            if "priv " in stripped[:20]:
                blocker = "syntax:priv"
            elif "mut " in line_text:
                blocker = "syntax:mut"
            elif "fails" in line_text or "?" in line_text:
                blocker = "syntax:fails_or_qmark"
            elif "<" in line_text and ">" in line_text:
                blocker = "syntax:generics"
            elif "std." in line_text:
                blocker = "syntax:qualified_path"
            else:
                blocker = f"syntax:punct:{tok}"
        elif re.match(r"^(?:0[xXbBoO]|\d+.*(?:[uif]\d+|_))", tok):
            blocker = "syntax:numeric_literal"
        elif tok in NARROW_OR_FLOAT_TYPES:
            blocker = f"type:{tok}"
        else:
            blocker = f"syntax:{tok}" if tok else "syntax:unknown"
    elif err_kind == "type mismatch":
        if tok in NARROW_OR_FLOAT_TYPES:
            blocker = f"type:primitive:{tok}"
        elif tok in STD_GENERIC_TYPES:
            blocker = f"type:std:{tok}"
        elif tok in ("mut", "own", "move", "ref", "&"):
            blocker = f"type:ownership:{tok}"
        elif tok == "std" or "std." in line_text[max(0, col_no - 5) : col_no + 25]:
            blocker = "type:qualified_std_path"
        elif tok == "(":
            blocker = "type:tuple_or_unit"
        elif tok == "fn":
            blocker = "type:fn_type"
        elif tok:
            blocker = f"type_mismatch:{tok}"
        else:
            blocker = "type_mismatch"
    elif err_kind == "unknown name":
        if tok == "std" or "std." in line_text[max(0, col_no - 4) : col_no + 20]:
            blocker = "name:std_module"
        else:
            blocker = f"unknown_name:{tok}" if tok else "unknown_name"
    elif err_kind == "service or failure mismatch":
        blocker = "service_or_failure_mismatch"
    elif err_kind == "arena or nesting limit":
        blocker = "arena_or_nesting_limit"
    elif err_kind == "duplicate item":
        blocker = "duplicate_item"

    return dict(
        err_kind=err_kind,
        blocker=blocker,
        byte_pos=byte_pos,
        file=rel,
        line=line_no,
        col=col_no,
        token=tok,
        snippet=stripped[:120],
    )


class GpuServer:
    """Persistent blood-gpu --server wrapper with safe stderr draining and crash recovery."""

    def __init__(self, gpu_bin: Path):
        self.gpu_bin = gpu_bin
        self.proc: sp.Popen[str] | None = None

    def _start(self) -> None:
        self.close()
        self.proc = sp.Popen(
            [str(self.gpu_bin), "--server"],
            stdin=sp.PIPE,
            stdout=sp.PIPE,
            stderr=sp.PIPE,
            text=True,
        )

    def close(self) -> None:
        if self.proc is not None:
            try:
                if self.proc.stdin:
                    self.proc.stdin.close()
                self.proc.wait(timeout=3)
            except Exception:
                try:
                    self.proc.kill()
                except Exception:
                    pass
            self.proc = None

    def __enter__(self) -> "GpuServer":
        self._start()
        return self

    def __exit__(self, *exc: Any) -> None:
        self.close()

    def _drain_stderr(self, expect_line: bool) -> str:
        assert self.proc is not None and self.proc.stderr is not None
        lines: list[str] = []
        if expect_line:
            line = self.proc.stderr.readline()
            if line:
                lines.append(line.strip())
        # Drain any extra immediately-available lines without blocking
        fd = self.proc.stderr.fileno()
        while True:
            r, _, _ = select.select([fd], [], [], 0.0)
            if not r:
                break
            extra = self.proc.stderr.readline()
            if not extra:
                break
            lines.append(extra.strip())
        return " | ".join(lines)

    def compile(self, out_path: Path, input_files: list[Path]) -> tuple[int, str]:
        if self.proc is None or self.proc.poll() is not None:
            self._start()
        assert self.proc is not None and self.proc.stdin is not None and self.proc.stdout is not None
        req = "\t".join(map(str, [out_path, *input_files])) + "\n"
        try:
            self.proc.stdin.write(req)
            self.proc.stdin.flush()
            out_line = self.proc.stdout.readline()
            if not out_line:
                err = self._drain_stderr(expect_line=False)
                self._start()
                return -1, f"gpu_server_crash: {err or 'EOF'}"
            rc = int(out_line.strip())
            err = self._drain_stderr(expect_line=(rc != 0))
            return rc, err
        except Exception as ex:
            self._start()
            return -1, f"gpu_server_exception: {ex}"


def discover_units(suites: set[str]) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Discover all upstream files and packages under ref/blood/."""
    file_units: list[dict[str, Any]] = []
    pkg_units: list[dict[str, Any]] = []

    def rel_str(p: Path) -> str:
        return str(p.relative_to(REF_BLOOD))

    # 1. skills/blood/examples (standalone files)
    if "skills_examples" in suites:
        base = REF_BLOOD / "skills" / "blood" / "examples"
        if base.is_dir():
            for f in sorted(base.rglob("*.blood")):
                if f.name == "package.blood":
                    continue
                file_units.append(
                    dict(
                        suite="skills_examples",
                        subsuite="skills_examples",
                        module=str(f.parent.relative_to(base)) if f.parent != base else ".",
                        name=str(f.relative_to(base)),
                        rel=rel_str(f),
                        path=f,
                        is_test=is_test_file(f),
                    )
                )

    # 2. examples (packages + files)
    if "examples" in suites:
        base = REF_BLOOD / "examples"
        if base.is_dir():
            for pkg_file in sorted(base.rglob("package.blood")):
                pkg_dir = pkg_file.parent
                pkg_name = str(pkg_dir.relative_to(base))
                all_files = [f for f in sorted(pkg_dir.rglob("*.blood")) if f.name != "package.blood"]
                non_test = [f for f in all_files if not is_test_file(f)]
                pkg_units.append(
                    dict(
                        suite="examples",
                        name=pkg_name,
                        rel=rel_str(pkg_dir),
                        dir=pkg_dir,
                        files=non_test or all_files,
                        all_file_count=len(all_files),
                        non_test_count=len(non_test),
                        total_bytes=sum(f.stat().st_size for f in (non_test or all_files)),
                    )
                )
            for f in sorted(base.rglob("*.blood")):
                if f.name == "package.blood":
                    continue
                parts = f.relative_to(base).parts
                file_units.append(
                    dict(
                        suite="examples",
                        subsuite="examples_test" if is_test_file(f) else "examples_src",
                        module=parts[0] if len(parts) > 1 else ".",
                        name=str(f.relative_to(base)),
                        rel=rel_str(f),
                        path=f,
                        is_test=is_test_file(f),
                    )
                )

    # 3. apps (packages + files)
    if "apps" in suites:
        base = REF_BLOOD / "apps"
        if base.is_dir():
            for pkg_file in sorted(base.rglob("package.blood")):
                pkg_dir = pkg_file.parent
                pkg_name = str(pkg_dir.relative_to(base))
                all_files = [f for f in sorted(pkg_dir.rglob("*.blood")) if f.name != "package.blood"]
                non_test = [f for f in all_files if not is_test_file(f)]
                pkg_units.append(
                    dict(
                        suite="apps",
                        name=pkg_name,
                        rel=rel_str(pkg_dir),
                        dir=pkg_dir,
                        files=non_test or all_files,
                        all_file_count=len(all_files),
                        non_test_count=len(non_test),
                        total_bytes=sum(f.stat().st_size for f in (non_test or all_files)),
                    )
                )
            for f in sorted(base.rglob("*.blood")):
                if f.name == "package.blood":
                    continue
                parts = f.relative_to(base).parts
                file_units.append(
                    dict(
                        suite="apps",
                        subsuite="apps_test" if is_test_file(f) else "apps_src",
                        module=parts[0] if len(parts) > 1 else ".",
                        name=str(f.relative_to(base)),
                        rel=rel_str(f),
                        path=f,
                        is_test=is_test_file(f),
                    )
                )

    # 4. std (files + whole-package size probe)
    if "std" in suites:
        base = REF_BLOOD / "std"
        if base.is_dir():
            all_files = [f for f in sorted(base.rglob("*.blood")) if f.name != "package.blood"]
            non_test = [f for f in all_files if not is_test_file(f)]
            pkg_units.append(
                dict(
                    suite="std",
                    name="std",
                    rel=rel_str(base),
                    dir=base,
                    files=non_test,
                    all_file_count=len(all_files),
                    non_test_count=len(non_test),
                    total_bytes=sum(f.stat().st_size for f in non_test),
                )
            )
            for f in all_files:
                parts = f.relative_to(base).parts
                mod = parts[0] if len(parts) > 1 else "<root>"
                t = is_test_file(f)
                file_units.append(
                    dict(
                        suite="std",
                        subsuite="std_tests" if t else "std_lib",
                        module=mod,
                        name=str(f.relative_to(base)),
                        rel=rel_str(f),
                        path=f,
                        is_test=t,
                    )
                )

    # 5. compiler (files + whole-package size probe)
    if "compiler" in suites:
        base = REF_BLOOD / "compiler"
        if base.is_dir():
            all_files = [f for f in sorted(base.rglob("*.blood")) if f.name != "package.blood"]
            non_test = [f for f in all_files if not is_test_file(f)]
            pkg_units.append(
                dict(
                    suite="compiler",
                    name="compiler",
                    rel=rel_str(base),
                    dir=base,
                    files=non_test,
                    all_file_count=len(all_files),
                    non_test_count=len(non_test),
                    total_bytes=sum(f.stat().st_size for f in non_test),
                )
            )
            for f in all_files:
                parts = f.relative_to(base).parts
                mod = parts[0] if len(parts) > 1 else "<root>"
                t = is_test_file(f)
                file_units.append(
                    dict(
                        suite="compiler",
                        subsuite="compiler_tests" if t else "compiler_src",
                        module=mod,
                        name=str(f.relative_to(base)),
                        rel=rel_str(f),
                        path=f,
                        is_test=t,
                    )
                )

    return file_units, pkg_units


def trap_category(stderr: bytes) -> str:
    m = TRAP_RE.search(stderr)
    return m.group(1).decode() if m else ""


def extract_entry(source_text: str) -> str | None:
    """Detect Blood entry symbol (`namespace.main` or `main`) if `pub fn main` exists."""
    if not re.search(r"(?m)^\s*pub\s+fn\s+main\b", source_text):
        return None
    m = re.search(r"(?m)^\s*namespace\s+([A-Za-z0-9_.]+)", source_text)
    return f"{m.group(1)}.main" if m else "main"


def oracle_verify_standalone(
    src_path: Path,
    gpu_exe: Path | None,
    check_llvm: bool = False,
) -> dict[str, Any]:
    """Run `.local/blood 0.0.26` on a standalone `.blood` file, plus differential exec if gpu_exe exists."""
    text = src_path.read_text(encoding="utf-8", errors="replace")
    entry = extract_entry(text)
    has_tests = bool(re.search(r'(?m)^\s*test\s+"', text))

    with tempfile.TemporaryDirectory(dir=BUILD_DIR) as work:
        folder = Path(work)
        sp.run(["git", "init", "-q", str(folder)], check=True)
        (folder / "package.blood").write_text('Package { name: "parity_probe" }\n')
        dest = folder / src_path.name
        dest.write_bytes(src_path.read_bytes())

        # Check via `.local/blood check`
        chk = sp.run(
            [str(CPU_BIN), "--db", "store", "check"],
            cwd=folder,
            capture_output=True,
            timeout=60,
        )
        info: dict[str, Any] = {
            "oracle_check_ok": chk.returncode == 0,
            "has_main": entry is not None,
            "has_tests": has_tests,
            "entry": entry,
            "diff_status": "not_run",
        }
        if chk.returncode != 0:
            info["oracle_err"] = chk.stderr.decode("utf-8", errors="replace").strip().splitlines()[:2]
            return info

        if gpu_exe is not None and gpu_exe.exists() and entry is not None:
            bld = sp.run(
                [str(CPU_BIN), "--db", "store", "build", "--dev", entry, "-o", "cpu_dev"],
                cwd=folder,
                capture_output=True,
                timeout=60,
            )
            if bld.returncode != 0:
                info["diff_status"] = "oracle_build_failed"
                info["oracle_err"] = bld.stderr.decode("utf-8", errors="replace").strip().splitlines()[:2]
                return info

            c_run = sp.run([str(folder / "cpu_dev")], cwd=folder, capture_output=True, timeout=30)
            g_run = sp.run([str(gpu_exe)], cwd=folder, capture_output=True, timeout=30)
            match = (c_run.returncode == g_run.returncode and c_run.stdout == g_run.stdout)
            if match and c_run.returncode == 101:
                match = trap_category(c_run.stderr) == trap_category(g_run.stderr) and bool(trap_category(c_run.stderr))
            elif match:
                match = (c_run.stderr == g_run.stderr)

            if match and check_llvm:
                lb = sp.run(
                    [str(CPU_BIN), "--db", "store_rel", "build", "--release", entry, "-o", "cpu_rel"],
                    cwd=folder,
                    capture_output=True,
                    timeout=60,
                )
                if lb.returncode == 0:
                    l_run = sp.run([str(folder / "cpu_rel")], cwd=folder, capture_output=True, timeout=30)
                    match = (
                        l_run.returncode == g_run.returncode
                        and l_run.stdout == g_run.stdout
                        and (
                            trap_category(l_run.stderr) == trap_category(g_run.stderr)
                            if l_run.returncode == 101
                            else l_run.stderr == g_run.stderr
                        )
                    )

            info["diff_status"] = "exact_match" if match else "runtime_mismatch"
            info["cpu_rc"] = c_run.returncode
            info["gpu_rc"] = g_run.returncode
            if not match:
                info["cpu_out"] = c_run.stdout[:120].decode("utf-8", errors="replace")
                info["gpu_out"] = g_run.stdout[:120].decode("utf-8", errors="replace")
                info["cpu_err"] = c_run.stderr[:120].decode("utf-8", errors="replace")
                info["gpu_err"] = g_run.stderr[:120].decode("utf-8", errors="replace")
        return info


def run_parity(
    gpu_bin: Path,
    suites: set[str],
    run_oracle: bool,
    check_llvm: bool,
) -> dict[str, Any]:
    t0 = time.perf_counter()
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    file_units, pkg_units = discover_units(suites)

    # Pre-read file contents + static feature inventory (CPU-only, fast, no GPU lock needed)
    file_bytes_cache: dict[Path, bytes] = {}
    file_features: dict[Path, list[str]] = {}
    feature_counts: Counter[str] = Counter()
    feature_by_suite: dict[str, Counter[str]] = defaultdict(Counter)

    for u in file_units:
        data = u["path"].read_bytes()
        file_bytes_cache[u["path"]] = data
        text = data.decode("utf-8", errors="replace")
        feats = scan_features(text)
        file_features[u["path"]] = feats
        for ft in feats:
            feature_counts[ft] += 1
            feature_by_suite[u["suite"]][ft] += 1

    # Serialize GPU server execution under `.local/gpu.lock`
    file_results: list[dict[str, Any]] = []
    pkg_results: list[dict[str, Any]] = []
    passed_file_exes: dict[str, Path] = {}

    lock_t0 = time.perf_counter()
    lock_wait_sec = 0.0
    with tempfile.TemporaryDirectory(dir=BUILD_DIR) as gpu_work:
        gpu_work_dir = Path(gpu_work)
        already_locked = os.environ.get("BLOOD_GPU_LOCKED") == "1"
        lock_fh = None
        if not already_locked:
            GPU_LOCK.parent.mkdir(parents=True, exist_ok=True)
            lock_fh = open(GPU_LOCK, "w")
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
        lock_wait_sec = time.perf_counter() - lock_t0
        gpu_t0 = time.perf_counter()
        try:
            with GpuServer(gpu_bin) as srv:
                # 1. File-level GPU scan
                for idx, u in enumerate(file_units):
                    out_exe = gpu_work_dir / f"f_{idx}"
                    rc, err = srv.compile(out_exe, [u["path"]])
                    data = file_bytes_cache[u["path"]]
                    rec: dict[str, Any] = {
                        "suite": u["suite"],
                        "subsuite": u["subsuite"],
                        "module": u["module"],
                        "name": u["name"],
                        "rel": u["rel"],
                        "bytes": len(data),
                        "lines": data.count(b"\n"),
                        "is_test": u["is_test"],
                        "gpu_ok": rc == 0 and out_exe.exists(),
                        "gpu_rc": rc,
                        "features": file_features[u["path"]],
                    }
                    if rec["gpu_ok"]:
                        rec["blocker"] = "PASS"
                        rec["err_kind"] = "ok"
                        passed_file_exes[u["rel"]] = out_exe
                    else:
                        rec.update(classify_blocker(err, [(u["rel"], data)]))
                        if out_exe.exists():
                            out_exe.unlink()
                    file_results.append(rec)

                # 2. Package-level GPU scan (multi-file packages)
                for idx, p in enumerate(pkg_units):
                    out_exe = gpu_work_dir / f"p_{idx}"
                    rc, err = srv.compile(out_exe, p["files"])
                    sources = [
                        (str(f.relative_to(REF_BLOOD)), file_bytes_cache.get(f) or f.read_bytes())
                        for f in p["files"]
                    ]
                    prec: dict[str, Any] = {
                        "suite": p["suite"],
                        "name": p["name"],
                        "rel": p["rel"],
                        "files_compiled": len(p["files"]),
                        "all_files": p["all_file_count"],
                        "total_bytes": p["total_bytes"],
                        "over_128mib": p["total_bytes"] > 128 * 1024 * 1024,
                        "gpu_ok": rc == 0 and out_exe.exists(),
                        "gpu_rc": rc,
                    }
                    if prec["gpu_ok"]:
                        prec["blocker"] = "PASS"
                        prec["err_kind"] = "ok"
                    else:
                        prec.update(classify_blocker(err, sources))
                        if out_exe.exists():
                            out_exe.unlink()
                    pkg_results.append(prec)
        finally:
            if lock_fh is not None:
                fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)
                lock_fh.close()

        gpu_elapsed = time.perf_counter() - gpu_t0

        # 3. Oracle verification (outside gpu.lock!)
        oracle_t0 = time.perf_counter()
        if run_oracle and CPU_BIN.exists():
            for rec in file_results:
                if rec["suite"] == "skills_examples" or rec["gpu_ok"]:
                    src_path = REF_BLOOD / rec["rel"]
                    exe = passed_file_exes.get(rec["rel"])
                    rec["oracle"] = oracle_verify_standalone(src_path, exe, check_llvm=check_llvm)
        oracle_elapsed = time.perf_counter() - oracle_t0

    # Aggregate summaries
    suite_summary: dict[str, dict[str, Any]] = {}
    for s in ["skills_examples", "examples", "apps", "std", "compiler"]:
        rows = [r for r in file_results if r["suite"] == s]
        if not rows:
            continue
        passed = sum(1 for r in rows if r["gpu_ok"])
        exact = sum(1 for r in rows if r.get("oracle", {}).get("diff_status") == "exact_match")
        near_pass = sum(1 for r in rows if r["blocker"] in ("library_no_main", "test_only_no_main"))
        blockers = Counter(r["blocker"] for r in rows if not r["gpu_ok"])
        suite_summary[s] = {
            "files": len(rows),
            "test_files": sum(1 for r in rows if r["is_test"]),
            "src_files": sum(1 for r in rows if not r["is_test"]),
            "total_bytes": sum(r["bytes"] for r in rows),
            "total_lines": sum(r["lines"] for r in rows),
            "gpu_compiled": passed,
            "oracle_exact_match": exact,
            "near_pass_no_main": near_pass,
            "pass_pct": round(100.0 * passed / len(rows), 2),
            "top_blockers": blockers.most_common(8),
        }

    overall_blockers = Counter(r["blocker"] for r in file_results if not r["gpu_ok"])
    overall_err_kinds = Counter(r["err_kind"] for r in file_results if not r["gpu_ok"])

    git_rev = sp.run(["git", "rev-parse", "--short", "HEAD"], cwd=WORK_ROOT, capture_output=True, text=True).stdout.strip()
    blood_ver = sp.run([str(CPU_BIN), "--version"], capture_output=True, text=True).stdout.strip() if CPU_BIN.exists() else "missing"

    return {
        "meta": {
            "timestamp_utc": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "git_rev": git_rev,
            "gpu_bin": str(gpu_bin),
            "blood_oracle": blood_ver,
            "suites": sorted(suites),
            "gpu_scan_sec": round(gpu_elapsed, 3),
            "lock_wait_sec": round(lock_wait_sec, 3),
            "oracle_sec": round(oracle_elapsed, 3),
            "total_sec": round(time.perf_counter() - t0, 3),
        },
        "totals": {
            "files": len(file_results),
            "packages": len(pkg_results),
            "total_bytes": sum(r["bytes"] for r in file_results),
            "total_lines": sum(r["lines"] for r in file_results),
            "gpu_compiled_files": sum(1 for r in file_results if r["gpu_ok"]),
            "gpu_compiled_packages": sum(1 for p in pkg_results if p["gpu_ok"]),
            "oracle_exact_match_files": sum(
                1 for r in file_results if r.get("oracle", {}).get("diff_status") == "exact_match"
            ),
            "near_pass_no_main_files": sum(
                1 for r in file_results if r["blocker"] in ("library_no_main", "test_only_no_main")
            ),
            "over_128mib_packages": [p["name"] for p in pkg_results if p["over_128mib"]],
        },
        "suite_summary": suite_summary,
        "first_blockers": overall_blockers.most_common(40),
        "error_kinds": overall_err_kinds.most_common(20),
        "feature_prevalence": feature_counts.most_common(),
        "feature_by_suite": {k: dict(v.most_common()) for k, v in feature_by_suite.items()},
        "packages": pkg_results,
        "files": file_results,
    }


def render_markdown(report: dict[str, Any]) -> str:
    m = report["meta"]
    t = report["totals"]
    lines: list[str] = []
    lines.append("# Upstream Blood Parity Dashboard (`blood-gpu` vs `.local/blood`)")
    lines.append("")
    lines.append(
        f"- **Generated:** `{m['timestamp_utc']}` | **Git rev:** `{m['git_rev']}` | "
        f"**Oracle:** `{m['blood_oracle']}`"
    )
    lines.append(
        f"- **Scope:** `{t['files']:,}` `.blood` files (`{t['total_lines']:,}` LOC, "
        f"`{t['total_bytes'] / (1024 * 1024):.2f}` MiB) across `{t['packages']}` upstream packages"
    )
    lines.append(
        f"- **Scan time:** GPU batch `{m['gpu_scan_sec']:.2f}s` (lock wait `{m.get('lock_wait_sec', 0.0):.2f}s`), "
        f"Oracle `{m['oracle_sec']:.2f}s`, Total `{m['total_sec']:.2f}s`"
    )
    lines.append(
        f"- **Current Parity:** **{t['gpu_compiled_files']}/{t['files']}** files GPU-compiled "
        f"(**{t['oracle_exact_match_files']}** oracle-verified exact runtime match, "
        f"**{t['near_pass_no_main_files']}** exited early on missing `pub fn main`), "
        f"**{t['gpu_compiled_packages']}/{t['packages']}** packages GPU-compiled"
    )
    if t.get("over_128mib_packages"):
        lines.append(
            f"- **Packages exceeding 128 MiB source cap:** `{', '.join(t['over_128mib_packages'])}`"
        )
    lines.append("")

    lines.append("Blood 0.0.26 assigns the host quote definition ID `7734937836434371375` to `std.Option`. Recheck it with `tests/with_std/quote_enum_record.blood` whenever the reference version changes.")
    lines.append("")

    # Suite scorecard
    lines.append("## 1. Suite Scorecard")
    lines.append("")
    lines.append("| Suite | Files (Src / Test) | LOC | Size (MiB) | GPU Compiled | Oracle Match | No-Main Early Exit | Top First Blocker |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|---|")
    for s in ["skills_examples", "examples", "apps", "std", "compiler"]:
        ss = report["suite_summary"].get(s)
        if not ss:
            continue
        top_b = f"`{ss['top_blockers'][0][0]}` ({ss['top_blockers'][0][1]})" if ss["top_blockers"] else "—"
        lines.append(
            f"| `{s}` | {ss['files']:,} ({ss['src_files']:,} / {ss['test_files']:,}) | "
            f"{ss['total_lines']:,} | {ss['total_bytes'] / (1024*1024):.2f} | "
            f"**{ss['gpu_compiled']}** ({ss['pass_pct']:.2f}%) | {ss['oracle_exact_match']} | "
            f"{ss['near_pass_no_main']} | {top_b} |"
        )
    lines.append("")

    # Ranked first blockers
    lines.append("## 2. Top First Blockers (by files blocked)")
    lines.append("")
    lines.append("| Rank | First Blocker | Files Blocked | % of Corpus | Raw `blood-gpu` Error Kind |")
    lines.append("|---:|---|---:|---:|---|")
    blocker_err: dict[str, Counter[str]] = defaultdict(Counter)
    for r in report["files"]:
        if not r["gpu_ok"]:
            blocker_err[r["blocker"]][r["err_kind"]] += 1
    for idx, (blk, cnt) in enumerate(report["first_blockers"][:25], 1):
        pct = 100.0 * cnt / max(1, t["files"])
        ek = blocker_err[blk].most_common(1)[0][0] if blocker_err[blk] else ""
        lines.append(f"| {idx} | `{blk}` | {cnt:,} | {pct:.1f}% | `{ek}` |")
    lines.append("")

    # Static feature prevalence
    lines.append("## 3. Static Upstream Blood Feature Prevalence (All Files)")
    lines.append("")
    lines.append("| Feature | Files Using Feature | % of Corpus | `skills` | `examples` | `apps` | `std` | `compiler` |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|")
    fbs = report["feature_by_suite"]
    for feat, cnt in report["feature_prevalence"]:
        pct = 100.0 * cnt / max(1, t["files"])
        lines.append(
            f"| `{feat}` | {cnt:,} | {pct:.1f}% | "
            f"{fbs.get('skills_examples', {}).get(feat, 0)} | "
            f"{fbs.get('examples', {}).get(feat, 0)} | "
            f"{fbs.get('apps', {}).get(feat, 0)} | "
            f"{fbs.get('std', {}).get(feat, 0)} | "
            f"{fbs.get('compiler', {}).get(feat, 0)} |"
        )
    lines.append("")

    # skills_examples detail
    skills = [r for r in report["files"] if r["suite"] == "skills_examples"]
    if skills:
        lines.append("## 4. Standalone Upstream Examples (`ref/blood/skills/blood/examples/`)")
        lines.append("")
        lines.append("| File | LOC | GPU | Oracle Check | Diff Match | First Blocker | Location & Snippet |")
        lines.append("|---|---:|---|---|---|---|---|")
        for r in skills:
            o = r.get("oracle", {})
            gpu_s = "PASS" if r["gpu_ok"] else f"FAIL ({r['gpu_rc']})"
            oc_s = "PASS" if o.get("oracle_check_ok") else ("FAIL" if "oracle_check_ok" in o else "—")
            dm_s = o.get("diff_status", "—")
            loc = "—" if r["gpu_ok"] else f"L{r.get('line', 0)}:{r.get('col', 0)} `{r.get('snippet', '').replace('|', '\\|')[:60]}`"
            lines.append(f"| `{r['name']}` | {r['lines']} | {gpu_s} | {oc_s} | `{dm_s}` | `{r['blocker']}` | {loc} |")
        lines.append("")

    # Packages detail (examples, apps, std, compiler)
    if report["packages"]:
        lines.append("## 5. Upstream Packages (`examples/`, `apps/`, `std/`, `compiler/`)")
        lines.append("")
        lines.append("| Suite | Package | Src Files (All) | Size (KiB) | GPU | First Blocker | First Failing Location |")
        lines.append("|---|---|---:|---:|---|---|---|")
        for p in report["packages"]:
            gpu_s = "PASS" if p["gpu_ok"] else f"FAIL ({p['gpu_rc']})"
            kb = p["total_bytes"] / 1024.0
            loc = "—" if p["gpu_ok"] else f"`{p.get('file', '')}:{p.get('line', 0)}:{p.get('col', 0)}`"
            lines.append(
                f"| `{p['suite']}` | `{p['name']}` | {p['files_compiled']} ({p['all_files']}) | "
                f"{kb:,.1f} | {gpu_s} | `{p['blocker']}` | {loc} |"
            )
        lines.append("")

    # Per-module breakdown for std and compiler
    for suite_name, title in [("std", "6. Standard Library Breakdown (`ref/blood/std/`)"), ("compiler", "7. Compiler Breakdown (`ref/blood/compiler/`)")]:
        rows = [r for r in report["files"] if r["suite"] == suite_name]
        if not rows:
            continue
        lines.append(f"## {title}")
        lines.append("")
        lines.append("| Module | Files (Src / Test) | LOC | GPU Pass | Top Blocker |")
        lines.append("|---|---:|---:|---:|---|")
        by_mod: dict[str, list[dict[str, Any]]] = defaultdict(list)
        for r in rows:
            by_mod[r["module"]].append(r)
        for mod, mrows in sorted(by_mod.items(), key=lambda kv: (-len(kv[1]), kv[0])):
            src_n = sum(1 for r in mrows if not r["is_test"])
            tst_n = sum(1 for r in mrows if r["is_test"])
            loc_n = sum(r["lines"] for r in mrows)
            ok_n = sum(1 for r in mrows if r["gpu_ok"])
            top_b = Counter(r["blocker"] for r in mrows if not r["gpu_ok"]).most_common(1)
            tb_s = f"`{top_b[0][0]}` ({top_b[0][1]})" if top_b else "PASS"
            lines.append(f"| `{mod}` | {len(mrows)} ({src_n} / {tst_n}) | {loc_n:,} | {ok_n} | {tb_s} |")
        lines.append("")

    lines.append("## 8. Known Gaps")
    lines.append("")
    lines.append("An early return skips the loop's heap reset. In a test with one million calls that each copied one two-word item before returning, peak resident memory reached about 23 MiB, the same as with an explicit tuple copy.")
    lines.append("")
    lines.append("Programs in `tests/gaps/` that Blood and `blood-gpu` judge differently. `verify.py` fails when one closes, so this list stays true.")
    lines.append("")
    lines.append("| Program | Blood | `blood-gpu` | Gap |")
    lines.append("|---|---|---|---|")
    for kind, here in (("reject", "accepts"), ("accept", "rejects"), ("run", "runs it differently")):
        for f in sorted((WORK_ROOT / "tests/gaps" / kind).glob("*.blood")):
            why = f.read_text().splitlines()[0].removeprefix("// GAP: ")
            lines.append(f"| `{f.stem}` | {"accepts" if kind == "run" else kind + "s"} | {here} | {why} |")
    lines.append("")
    lines += [
        "With `--std`, these parts of std's runtime answer differently from Blood's build:",
        "",
        "| Part | Difference |",
        "|---|---|",
        "| Allocation profile | `BLOOD_PROFILE_STATS_FD` and the other `BLOOD_PROFILE_*` variables have no effect: std's profiler counts its own allocator, and `blood-gpu` has another |",
        "| Room in a string | `std.text.with_capacity` and `reserve` keep no room, so a push makes a new string; what a program reads is the same |",
        "| Dynamic symbols | std's optional `dlopen` and `dlsym` lookups find nothing, because a program has no dynamic linker |",
        "| C code of a package | `c_sources` are compiled and placed in the program, without libc except `memcpy`, `memmove`, `memset`, `memcmp`, `bcmp` and `strlen`, which compilers call on their own. A build refuses by name what that cannot hold: an undefined C symbol such as `malloc`, thread-local data, constructors, and `libs` (an `optional=` one is ignored). A call with more than 6 integer or 8 float arguments, and a closure given to C, are refused at the C name. `tests/c_link.py` holds these |",
        "| Lock diagnostics | std's own lock checker gets no hook at the exit of a thread or in a forked child |",
        "| Very large C blocks | `calloc` and `realloc` of std give 0, and `posix_memalign` ENOMEM, for more than 16 GiB, which is the most the heap can hold. Blood does so only for what the system cannot map, which depends on the machine: with 60 GiB of memory it still got 64 GiB, but not 256 GiB. A large `calloc` also takes its memory at once, since the block is cleared; glibc leaves that to the first use |",
        "| A full heap | when a smaller block no longer fits, the program stops with `heap_exhaustion`; in Blood the same call may succeed or give 0. std's own `rt_alloc` stops at every size it cannot serve, where Blood gives 0 to a caller that then stops |",
        "",
    ]
    lines.append("---")
    lines.append("Reproduce: `python3 tests/parity.py` (supports `--gpu PATH`, `--suite ...`, `--llvm`, `--diff docs/parity.json`).")
    lines.append("")
    return "\n".join(lines)


def print_diff(old_path: Path, new_report: dict[str, Any]) -> None:
    old = json.loads(old_path.read_text())
    old_map = {r["rel"]: r for r in old.get("files", [])}
    new_map = {r["rel"]: r for r in new_report.get("files", [])}
    newly_passing = sorted(k for k, r in new_map.items() if r["gpu_ok"] and not old_map.get(k, {}).get("gpu_ok"))
    regressed = sorted(k for k, r in new_map.items() if not r["gpu_ok"] and old_map.get(k, {}).get("gpu_ok"))
    changed_blocker = sum(
        1
        for k, r in new_map.items()
        if k in old_map and not r["gpu_ok"] and not old_map[k]["gpu_ok"] and r["blocker"] != old_map[k]["blocker"]
    )
    print(f"\nDiff vs {old_path}:")
    print(f"  Newly passing: {len(newly_passing)}")
    for k in newly_passing[:20]:
        print(f"    + {k}")
    print(f"  Regressed:     {len(regressed)}")
    for k in regressed[:20]:
        print(f"    - {k}")
    print(f"  Shifted blocker (progressed/changed): {changed_blocker}")


def main() -> int:
    ap = argparse.ArgumentParser(description="Exhaustive upstream Blood parity matrix for blood-gpu")
    ap.add_argument("--gpu", type=Path, default=DEFAULT_GPU, help="Path to blood-gpu binary")
    ap.add_argument(
        "--suite",
        type=str,
        default="skills_examples,examples,apps,std,compiler",
        help="Comma-separated suites to scan",
    )
    ap.add_argument("--json", type=Path, default=WORK_ROOT / "docs" / "parity.json", help="Output JSON path")
    ap.add_argument("--md", type=Path, default=WORK_ROOT / "docs" / "parity.md", help="Output Markdown dashboard path")
    ap.add_argument("--no-write", action="store_true", help="Do not write JSON/Markdown files")
    ap.add_argument("--no-oracle", action="store_true", help="Skip .local/blood oracle checks")
    ap.add_argument("--llvm", action="store_true", help="Also compare GPU-passing binaries against blood --release")
    ap.add_argument("--diff", type=Path, default=None, help="Compare against a baseline parity.json")
    args = ap.parse_args()

    if not args.gpu.exists():
        print(f"ERROR: blood-gpu binary not found at {args.gpu}", file=sys.stderr)
        return 2
    if not REF_BLOOD.is_dir():
        print(f"ERROR: upstream ref/blood not found at {REF_BLOOD}", file=sys.stderr)
        return 2

    suites = {s.strip() for s in args.suite.split(",") if s.strip()}
    report = run_parity(args.gpu, suites, run_oracle=not args.no_oracle, check_llvm=args.llvm)

    t = report["totals"]
    m = report["meta"]
    print(
        f"Upstream Blood Parity ({m['git_rev']}): "
        f"{t['gpu_compiled_files']}/{t['files']} files GPU-compiled, "
        f"{t['oracle_exact_match_files']} oracle exact match, "
        f"{t['near_pass_no_main_files']} near-pass (no main), "
        f"{t['gpu_compiled_packages']}/{t['packages']} packages GPU-compiled "
        f"[gpu={m['gpu_scan_sec']:.2f}s oracle={m['oracle_sec']:.2f}s]"
    )
    print("Top 10 first blockers:")
    for blk, cnt in report["first_blockers"][:10]:
        print(f"  {cnt:5d}  {blk}")

    if args.diff and args.diff.exists():
        print_diff(args.diff, report)

    if not args.no_write:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        args.md.parent.mkdir(parents=True, exist_ok=True)
        args.json.write_text(json.dumps(report, indent=2) + "\n")
        args.md.write_text(render_markdown(report))
        print(f"Wrote {args.json} and {args.md}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
