#!/usr/bin/env python3
"""Compile and audit upstream Blood example and app packages (`ref/blood/examples/`, `ref/blood/apps/`).

Usage:
  python3 tools/packages.py --blood-only
      Asks Blood about every package and keeps its answers in OUT_DIR/blood.json. This takes
      minutes and no GPU, so run it without bench/gpu.sh.
  bench/gpu.sh check python3 tools/packages.py [--gpu build/blood-gpu] [--update-parity [--commit HASH]]
      Checks, compiles and runs every package on the GPU. --update-parity needs the answers above.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile


WORK_ROOT = pathlib.Path(__file__).resolve().parents[1]


def detect_repo_root() -> pathlib.Path:
    try:
        out = subprocess.check_output(
            ["git", "rev-parse", "--git-common-dir"],
            cwd=WORK_ROOT,
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        common = pathlib.Path(out)
        if not common.is_absolute():
            common = (WORK_ROOT / common).resolve()
        return common.parent
    except Exception:
        return WORK_ROOT


REPO_ROOT = detect_repo_root()
REF_BLOOD = REPO_ROOT / "ref" / "blood"
CPU_BIN = REPO_ROOT / ".local" / "blood"
ERR_RE = re.compile(r"^(.+?)\s+at byte\s+(-?\d+)\s*$")

for _env_name, _sub in (
    ("TMPDIR", "tmp"),
    ("BLOOD_CACHE_DIR", "cache/blood"),
    ("XDG_CACHE_HOME", "cache"),
):
    _p = REPO_ROOT / ".local" / _sub
    _p.mkdir(parents=True, exist_ok=True)
    os.environ[_env_name] = str(_p)

# Examples that sit outside ref/blood/workspace.blood and depend on workspace pkg/* members.
STANDALONE_WORKSPACE_EXAMPLES = {"examples/easyracer", "examples/llm-gateway"}


def strip_comments(text: str) -> str:
    return re.sub(r"//[^\n]*", "", text)


def parse_bracket_block(text: str, key: str) -> str:
    m = re.search(rf"(?<!test_)\b{key}\s*:\s*\[", text)
    if not m:
        return ""
    i = m.end()
    depth = 1
    out = []
    while i < len(text) and depth > 0:
        ch = text[i]
        if ch == "[":
            depth += 1
        elif ch == "]":
            depth -= 1
            if depth == 0:
                break
        out.append(ch)
        i += 1
    return "".join(out)


def parse_pkg_info(pb: pathlib.Path) -> dict:
    txt = strip_comments(pb.read_text(errors="replace"))
    m_name = re.search(r'\bname\s*:\s*"([^"]+)"', txt)
    m_entry = re.search(r'\bentry\s*:\s*"([^"]+)"', txt)
    m_src = re.search(r'\bsrc\s*:\s*"([^"]+)"', txt)
    deps_blk = parse_bracket_block(txt, "deps")
    deps = re.findall(r'\bname\s*:\s*"([^"]+)"', deps_blk)
    return {
        "name": m_name.group(1) if m_name else pb.parent.name,
        "entry": m_entry.group(1) if m_entry else None,
        "src": m_src.group(1) if m_src else ".",
        "deps": deps,
        # Files that Blood never reads, such as programs it is meant to refuse. Written from the root of the workspace.
        "unloaded": re.findall(r'"([^"]+)"', parse_bracket_block(txt, "unloaded")),
        "dir": pb.parent,
    }


def is_test_file(p: pathlib.Path, root: pathlib.Path) -> bool:
    rel_parts = p.relative_to(root).parts
    if any(part in ("tests", "test") for part in rel_parts[:-1]):
        return True
    stem = p.stem.lower()
    return stem.endswith("_test") or stem.endswith("_tests") or stem in ("tests", "test")


def collect_pkg_files(info: dict, all_pkg_dirs: set[pathlib.Path]) -> list[pathlib.Path]:
    src_dir = info["dir"] / info["src"]
    if not src_dir.is_dir():
        src_dir = info["dir"]
    files = []
    for f in sorted(src_dir.rglob("*.blood")):
        if f.name in ("package.blood", "workspace.blood"):
            continue
        skip = False
        cur = f.parent
        while cur != src_dir and cur != info["dir"]:
            if cur in all_pkg_dirs:
                skip = True
                break
            cur = cur.parent
        if skip or is_test_file(f, src_dir):
            continue
        rel = f.relative_to(REF_BLOOD) if f.is_relative_to(REF_BLOOD) else f
        if any(rel.match(pattern) for pattern in info["unloaded"]):
            continue
        files.append(f)
    return files


def build_pkg_map() -> tuple[dict[str, dict], set[pathlib.Path]]:
    pm = {}
    dirs = set()
    for pb in sorted((REF_BLOOD / "pkg").rglob("package.blood")):
        info = parse_pkg_info(pb)
        pm[info["name"]] = info
        dirs.add(pb.parent)
    return pm, dirs


def resolve_files(
    pb: pathlib.Path, pkg_map: dict[str, dict], all_pkg_dirs: set[pathlib.Path]
) -> tuple[dict, list[pathlib.Path], list[pathlib.Path]]:
    info = parse_pkg_info(pb)
    seen = set()
    order = []

    def visit(dep_name: str):
        if dep_name in seen or dep_name not in pkg_map:
            return
        seen.add(dep_name)
        dinfo = pkg_map[dep_name]
        for sub in dinfo["deps"]:
            visit(sub)
        order.append(dinfo)

    for d in info["deps"]:
        visit(d)

    own_files = collect_pkg_files(info, all_pkg_dirs)
    # The manifests that name C code go behind the files, which blood-gpu compiles with the program.
    info["manifests"] = [d / "package.blood" for d in [*(o["dir"] for o in order), info["dir"]]
                         if "c_sources" in strip_comments((d / "package.blood").read_text(errors="replace"))]
    files = []
    seen_files = set()
    for dinfo in order:
        for f in collect_pkg_files(dinfo, all_pkg_dirs):
            if f not in seen_files:
                seen_files.add(f)
                files.append(f)
    for f in own_files:
        if f not in seen_files:
            seen_files.add(f)
            files.append(f)
    return info, own_files, files


def uses_std_tasks(files: list[pathlib.Path]) -> bool:
    for f in files:
        if "std.tasks." in f.read_text(errors="replace"):
            return True
    return False


def uses_cli_command(files: list[pathlib.Path]) -> bool:
    for f in files:
        if "cli.Command" in f.read_text(errors="replace"):
            return True
    return False


def map_byte_offset(files: list[pathlib.Path], offset: int) -> dict:
    if offset < 0:
        return {"file": "<std>", "line": 0, "col": 0, "snippet": f"offset {offset}"}
    cur = 0
    for f in files:
        data = f.read_bytes()
        end = cur + len(data) + 1
        if offset < end:
            local = min(offset - cur, len(data))
            before = data[:local]
            line = before.count(b"\n") + 1
            col = local - before.rfind(b"\n")
            lines = data.splitlines()
            snippet = lines[line - 1].decode(errors="replace").strip() if 0 <= line - 1 < len(lines) else ""
            return {
                "file": str(f.relative_to(REF_BLOOD)),
                "line": line,
                "col": col,
                "snippet": snippet[:120],
            }
        cur = end
    return {"file": "<eof>", "line": 0, "col": 0, "snippet": f"offset {offset} >= {cur}"}


def is_oom(proc, rc, msgs: list[str]) -> bool:
    """A lack of memory says nothing about the package. A killed server counts as one, any other lost server is a crash."""
    joined = " | ".join(msgs).lower()
    return "out of memory" in joined or "bad_alloc" in joined or (rc is None and proc.wait() == -9)


def start_server(gpu: pathlib.Path, std_dir: pathlib.Path):
    return subprocess.Popen(
        [str(gpu), "--std", str(std_dir), "--server"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
    )


def run_req(proc, target: str, files: list[pathlib.Path]):
    line = "\t".join([target] + [str(f) for f in files]) + "\n"
    try:
        proc.stdin.write(line)
        proc.stdin.flush()
    except BrokenPipeError:
        return None, ["broken pipe"]
    msgs = []
    rc = None
    while True:
        s = proc.stdout.readline()
        if not s:
            break
        st = s.strip()
        if st in ("0", "1", "2"):
            rc = int(st)
            break
        msgs.append(st)
    return rc, msgs


def ask_blood(rel: str, cmd: list[str], cwd: pathlib.Path) -> str:
    """The last line of Blood's refusal, or "" if it accepts. Stops when Blood could not be asked."""
    try:
        r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=600)
    except subprocess.TimeoutExpired:
        sys.exit(f"{rel}: Blood took more than 600 s, so its answer is unknown: {' '.join(cmd)}")
    if r.returncode == 0:
        return ""
    lines = [x for x in r.stderr.splitlines() if x.strip() and not x.startswith("blood: ignoring cache")]
    if r.returncode < 0 or not lines or any(re.search(r"--db|cache|database|No space|too many open", x) for x in lines if x.startswith("error")):
        sys.exit(f"{rel}: Blood could not be asked (status {r.returncode}): {lines[-1] if lines else 'no message'}")
    return lines[-1]


def blood_digest() -> str:
    return hashlib.sha256(CPU_BIN.read_bytes()).hexdigest()


def kept_answers(path: pathlib.Path, names: set[str]) -> dict[str, tuple[int, str]] | None:
    """What --blood-only wrote, if it was this Blood and these packages."""
    if not path.exists():
        return None
    kept = json.loads(path.read_text())
    if kept["blood"] != blood_digest() or set(kept["packages"]) != names:
        print(f"{path} is from another Blood or another set of packages, so it is not used", file=sys.stderr)
        return None
    return {k: (rc, msg) for k, (rc, msg) in kept["packages"].items()}


def verify_blood_checks(pbs: list[pathlib.Path], work_build: pathlib.Path) -> dict[str, tuple[int, str]]:
    """What Blood says about each package: check, and for one with an entry also build --dev and --release.

    Maps the package to its exit status and to what ran, or to the first refusal."""
    db_root = REPO_ROOT / ".local" / "cache" / "blood" / "packages_verify"
    db_root.mkdir(parents=True, exist_ok=True)
    ws_db = db_root / "workspace"
    results: dict[str, tuple[int, str]] = {}

    # Stage standalone workspace examples (easyracer, llm-gateway) with pkg/ in a temp dir under build/.
    ex_stage = work_build / "ex_blood_stage"
    if ex_stage.exists():
        shutil.rmtree(ex_stage)
    ex_stage.mkdir(parents=True, exist_ok=True)
    subprocess.run(["git", "init", "-q", str(ex_stage)], check=True)
    (ex_stage / "workspace.blood").write_text(
        'Workspace { members: ["easyracer", "llm-gateway", "pkg/**"] }\n'
    )
    shutil.copytree(REF_BLOOD / "examples" / "easyracer", ex_stage / "easyracer")
    shutil.copytree(REF_BLOOD / "examples" / "llm-gateway", ex_stage / "llm-gateway")
    shutil.copytree(REF_BLOOD / "pkg", ex_stage / "pkg")
    ex_db = work_build / "ex_stage_db"  # Blood ties a database to its workspace, and this one is new
    shutil.rmtree(ex_db, ignore_errors=True)

    out_bins = work_build / "blood_bins"
    out_bins.mkdir(parents=True, exist_ok=True)

    for pb in pbs:
        d = pb.parent
        rel = str(d.relative_to(REF_BLOOD))
        info = parse_pkg_info(pb)
        if rel in STANDALONE_WORKSPACE_EXAMPLES:
            cwd = ex_stage / d.name
            db = ex_db
        elif rel.startswith("apps/"):
            cwd = d
            db = ws_db
        else:
            cwd = d
            db = db_root / f"ex_{d.name}"

        said = ask_blood(rel, [str(CPU_BIN), "--db", str(db), "check"], cwd)
        if said:
            results[rel] = (1, f"check: {said}")
            continue

        if info["entry"]:
            failed_mode = None
            for mode in ("dev", "release"):
                b_out = out_bins / f"{rel.replace('/', '_')}_{mode}"
                cmd = [str(CPU_BIN), "--db", str(db), "build", f"--{mode}", "-o", str(b_out)]
                said = ask_blood(rel, cmd, cwd)
                if said:
                    failed_mode = f"build --{mode}: {said}"
                    break
            if failed_mode:
                results[rel] = (1, failed_mode)
                continue

        results[rel] = (0, "built" if info["entry"] else "checked")

    return results


def blood_summary(results: dict[str, tuple[int, str]] | None) -> str:
    """Only what this run measured."""
    if results is None:
        return "not asked"
    refused = {k: msg for k, (rc, msg) in results.items() if rc != 0}
    built = sum(1 for rc, msg in results.values() if rc == 0 and msg == "built")
    checked = sum(1 for rc, msg in results.values() if rc == 0 and msg == "checked")
    text = f"{len(refused)} of {len(results)} ({built} pass `blood check` and build with `--dev` and `--release`, {checked} without an entry, where only `blood check` ran)"
    if refused:
        text += ": " + ", ".join(f"`{k}` ({msg})" for k, msg in sorted(refused.items()))
    return text


def format_parity_section(rows: list[dict], commit: str, date_str: str, blood: dict[str, tuple[int, str]]) -> str:
    n_check = sum(1 for r in rows if r["status"] == "checks, not run")
    n_compile = sum(1 for r in rows if r["status"] in ("compiles, not run", "runs, matches Blood"))
    n_run = sum(1 for r in rows if r["status"] == "runs, matches Blood")
    n_examples = sum(1 for r in rows if r["pkg"].startswith("examples/"))
    run_str = str(n_run) if n_compile == 0 or n_run > 0 else "not measured"
    lines = [
        "## 5. Upstream Packages (`examples/`, `apps/`)",
        "",
        f"Measured on commit `{commit}` ({date_str}) with `--std ref/blood/std` across all {len(rows)} packages in `ref/blood/examples/` ({n_examples}) and `ref/blood/apps/` ({len(rows) - n_examples}). `examples/easyracer` and `examples/llm-gateway` sit outside `ref/blood/workspace.blood`, so Blood gets them in a temporary workspace with `pkg/**`. "
        f"(The earlier 30-package total also included `std` and `compiler`; this section covers the example and application packages only.)",
        "",
        f"- **Passes `--check`:** {n_check} (library packages without a runnable `main`, such as `examples/c-host`)",
        f"- **Compiles:** {n_compile}",
        f"- **Runs with same exit code and output as Blood:** {run_str}",
        f"- **Refused by Blood itself:** {blood_summary(blood)}",
        "",
        "| Suite | Package | Own Files/Lines | All Files/Lines | Uses `std.tasks` | Uses `cli.Command` | Status | First Cause | First Failing Location |",
        "|---|---|---:|---:|---|---|---|---|---|",
    ]
    for r in rows:
        suite, pkg = r["pkg"].split("/", 1)
        own = f"{r['own_files']}/{r['own_lines']}"
        all_fl = f"{r['all_files']}/{r['all_lines']}"
        tasks = "yes" if r["uses_tasks"] else "no"
        cli_cmd = "yes" if r["uses_cli_command"] else "no"
        loc = f"`{r['loc']['file']}:{r['loc']['line']}:{r['loc']['col']}`" if r.get("loc") else "—"
        cause = r["first_cause"].replace("|", "\\|")
        lines.append(f"| `{suite}` | `{pkg}` | {own} | {all_fl} | {tasks} | {cli_cmd} | {r['status']} | {cause} | {loc} |")
    lines.append("")
    return "\n".join(lines)


def update_parity_md(parity_path: pathlib.Path, section_md: str):
    text = parity_path.read_text()
    m = re.search(r"^## 5\. Upstream Packages[^\n]*\n.*?(?=^## 6\.)", text, re.S | re.M)
    if not m:
        raise RuntimeError(f"Could not find section 5 in {parity_path}")
    updated = text[: m.start()] + section_md + "\n" + text[m.end() :]
    parity_path.write_text(updated)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--gpu", type=pathlib.Path, default=WORK_ROOT / "build" / "blood-gpu")
    ap.add_argument("--std", type=pathlib.Path, default=REF_BLOOD / "std")
    ap.add_argument("--out-dir", type=pathlib.Path, default=WORK_ROOT / "build" / "packages_out")
    ap.add_argument("--json", type=pathlib.Path, default=None)
    ap.add_argument("--update-parity", action="store_true", help="Update only Section 5 of docs/parity.md; needs the answers of --blood-only")
    ap.add_argument("--blood-only", action="store_true", help="Only ask Blood about every package (check, and build --dev and --release where there is an entry) and keep its answers in OUT_DIR/blood.json. Needs no GPU, so run it without bench/gpu.sh")
    ap.add_argument("--commit", type=str, default="", help="Commit hash to record in docs/parity.md")
    args = ap.parse_args()

    gpu = args.gpu.resolve()
    args.out_dir.mkdir(parents=True, exist_ok=True)
    pkg_map, all_pkg_dirs = build_pkg_map()
    pbs = sorted(
        list((REF_BLOOD / "examples").glob("*/package.blood"))
        + list((REF_BLOOD / "apps").glob("*/package.blood"))
    )

    answers = args.out_dir / "blood.json"
    if args.blood_only:
        asked = verify_blood_checks(pbs, args.out_dir)
        answers.write_text(json.dumps({"blood": blood_digest(), "packages": asked}, indent=1) + "\n")
        print(f"Blood refuses:  {blood_summary(asked)}")
        return
    blood = kept_answers(answers, {str(pb.parent.relative_to(REF_BLOOD)) for pb in pbs})
    if args.update_parity and blood is None:
        ap.error("--update-parity states what Blood accepts, so run --blood-only first, without bench/gpu.sh")

    proc = start_server(gpu, args.std.resolve())
    rows = []
    for pb in pbs:
        rel = str(pb.parent.relative_to(REF_BLOOD))
        info, own_files, files = resolve_files(pb, pkg_map, all_pkg_dirs)
        own_lines = sum(f.read_text(errors="replace").count("\n") for f in own_files)
        all_lines = sum(f.read_text(errors="replace").count("\n") for f in files)
        tasks = uses_std_tasks(own_files)
        cli_cmd = uses_cli_command(own_files)

        out_bin = args.out_dir / rel.replace("/", "_")
        if out_bin.exists():
            out_bin.unlink()
        is_lib = info["entry"] is None
        target = "--check" if is_lib else str(out_bin)
        rc, msgs = run_req(proc, target, files + info["manifests"])
        if rc is None or is_oom(proc, rc, msgs):
            proc.kill()
            proc = start_server(gpu, args.std.resolve())
            rc, msgs = run_req(proc, target, files + info["manifests"])
        if is_oom(proc, rc, msgs):
            proc.kill()
            print(f"{rel}: not enough memory, twice", file=sys.stderr)
            sys.exit(75)
        if rc is None:
            msgs = [f"compiler crashed, status {proc.wait()}"] + msgs
            proc = start_server(gpu, args.std.resolve())

        loc = None
        err_msg = " | ".join(msgs)
        for mline in msgs:
            m = ERR_RE.match(mline)
            if m:
                loc = map_byte_offset(files, int(m.group(2)))
                err_msg = m.group(1)
                break

        if rc == 0:
            status = "checks, not run" if is_lib else "compiles, not run"
            first_cause = "—"
        else:
            status = "crashed" if rc is None else f"refused ({rc})"
            first_cause = f"`{err_msg}`"

        rows.append({
            "pkg": rel,
            "own_files": len(own_files),
            "own_lines": own_lines,
            "all_files": len(files),
            "all_lines": all_lines,
            "uses_tasks": tasks,
            "uses_cli_command": cli_cmd,
            "status": status,
            "first_cause": first_cause,
            "loc": loc,
        })

    proc.stdin.close()
    proc.wait()

    n_check = sum(1 for r in rows if r["status"] == "checks, not run")
    n_compile = sum(1 for r in rows if r["status"] in ("compiles, not run", "runs, matches Blood"))
    n_run = sum(1 for r in rows if r["status"] == "runs, matches Blood")

    for r in rows:
        loc_s = f" @ {r['loc']['file']}:{r['loc']['line']}:{r['loc']['col']}" if r["loc"] else ""
        t_s = "tasks" if r["uses_tasks"] else "-"
        c_s = "cli" if r["uses_cli_command"] else "-"
        print(f"{r['pkg']:22s} {t_s:5s} {c_s:3s} {r['status']:18s} {r['first_cause']}{loc_s}")

    run_str = str(n_run) if n_compile == 0 or n_run > 0 else "not measured"
    print("")
    print(f"passes --check: {n_check}")
    print(f"compiles:       {n_compile}")
    print(f"runs matching:  {run_str}")
    print(f"Blood refuses:  {blood_summary(blood)}")

    if args.json:
        args.json.write_text(json.dumps(rows, indent=2) + "\n")

    if args.update_parity:
        commit = args.commit
        if not commit:
            commit = subprocess.check_output(
                ["git", "rev-parse", "--short", "HEAD"], cwd=WORK_ROOT, text=True
            ).strip()
        date_str = dt.date.today().isoformat()
        section = format_parity_section(rows, commit, date_str, blood)
        update_parity_md(WORK_ROOT / "docs" / "parity.md", section)
        print(f"Updated Section 5 of {WORK_ROOT / 'docs' / 'parity.md'} for {commit} ({date_str})")

    crashed = [r["pkg"] for r in rows if r["status"] == "crashed"]
    if crashed:
        sys.exit(f"the compiler crashed on: {', '.join(crashed)}")


if __name__ == "__main__":
    main()
