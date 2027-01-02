"""Declarations of upstream's own programs, taken from its files with all that they refer to."""
import re
from functools import lru_cache
from pathlib import Path

UPSTREAM = Path(__file__).resolve().parents[1] / "ref" / "blood"
OWN = {"Copy", "Eq", "Ord", "Show"}  # written by the compiler, not by a deriver
HEAD = re.compile(r"^(?:pub |priv )?(?:linear )?(struct|enum) ([\w.]+)[^\n{;]*\{", re.M)


def closing(text, at):
    """The end of the braces that open at text[at], past strings and comments."""
    depth = 0
    for m in re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|[{}]').finditer(text, at):
        depth += {"{": 1, "}": -1}.get(m.group(), 0)
        if not depth:
            return m.end()
    raise ValueError(text[at:at + 80])


@lru_cache(None)
def declarations(package):
    """Each struct and enum of a package by its last name: text with header lines, file."""
    found = {}
    for f in sorted((UPSTREAM / package).rglob("*.blood")):
        if "_tests" in f.name or "_fixture" in f.name or {"tests", "refusals"} & set(f.parts):
            continue
        text = f.read_text()
        for m in HEAD.finditer(text):
            begin = text.rfind("\n\n", 0, m.start()) + 2
            header = text[begin:m.start()]
            lines = []
            for line in reversed(header.splitlines()):
                if not re.match(r"\s*(@|///|//|[a-z_]+:|\)|about|examples|\"|\])|\s+", line):
                    break
                lines.append(line)
            found.setdefault(m.group(2).split(".")[-1],
                             ("\n".join(reversed(lines)) + "\n" + text[m.start():closing(text, m.end() - 1)] + "\n", str(f)))
    return found


def derives(text):
    """The derives of a declaration that run a deriver."""
    m = re.search(r"^@derive\(([^)]*)\)", text, re.M)
    names = [d.strip().split("(")[0] for d in m.group(1).split(",")] if m else []
    return [d for d in names if d and d.removeprefix("std.") not in OWN]


def closure(package, names):
    """These declarations and all of the package that they name, as one program text."""
    have, todo, out = declarations(package), list(names), {}
    while todo:
        n = todo.pop()
        if n in out or n not in have:
            continue
        out[n] = have[n][0]
        bare = re.sub(r'"(?:\\.|[^"\\])*"|//[^\n]*', "", out[n])
        todo += re.findall(r"\b[A-Z]\w*", bare)
    return "\n".join(out[k] for k in sorted(out))
