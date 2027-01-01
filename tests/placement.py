"""python3 tests/placement.py [BINARY]: the helpers of parse and resolve that nearly every expression runs lie side by side.
Needs no GPU.

The compiler places the functions of a kernel by mangled name. With its six far apart, resolve took 4% longer on
rich-1024, without one instruction more. A new name that sorts between them, or a rename, would do that again.
"""
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GROUPS = {
    "_Z7resolve3Jobi": ["lowerCall", "lowerData", "lowerGive", "lowerGoal", "lowerLeaf", "lowerTree"],
    "_Z5parse3Jobi": ["parseBody", "parseDeps", "parseGive", "parseList", "parseOper", "parsePrim", "parseStmt"],
}


def unpacked(data):
    if data[:4] != b"\x28\xb5\x2f\xfd":
        return data
    try:
        from compression import zstd
        return zstd.ZstdDecompressor().decompress(data)  # padding follows the frame
    except ImportError:
        # It reports the padding behind the frame as an error. images() looks at what came out.
        return subprocess.run(["zstd", "-dcq"], input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout


def images(binary):
    """The machine code images in the fat binaries of an executable."""
    data, at = binary.read_bytes(), -1
    while (at := data.find(struct.pack("<I", 0xBA55ED50), at + 1)) >= 0:
        _, header, size = struct.unpack_from("<HHQ", data, at + 4)
        place, end = at + header, at + header + size
        while place < end:
            kind, _, head, length = struct.unpack_from("<HHIQ", data, place)
            if not head + length:
                break
            if kind == 2:
                image = unpacked(data[place + head:place + head + length])
                if image[:4] == b"\x7fELF":
                    yield image
            place += head + length


def functions(image, kernel):
    """(address, name) of the functions in the section of a kernel, in order; none if the image lacks it."""
    table, = struct.unpack_from("<Q", image, 40)
    count, names = struct.unpack_from("<HH", image, 60)
    sections = [struct.unpack_from("<IIQQQQIIQQ", image, table + 64 * i) for i in range(count)]

    def text(at):
        return image[at:image.index(b"\0", at)].decode()
    titles = [text(sections[names][4] + s[0]) for s in sections]
    if ".text." + kernel not in titles:
        return []
    own, found = titles.index(".text." + kernel), []
    for s in sections:
        if s[1] != 2:
            continue
        for at in range(s[4], s[4] + s[5], 24):
            name, info, _, section, value, _ = struct.unpack_from("<IBBHQQ", image, at)
            if section == own and info & 15 == 2:
                found.append((value, text(sections[s[6]][4] + name).replace(f"${kernel}$", "")))
    return sorted(found)


def problem(names, group):
    """What keeps the group from being one block, or an empty text."""
    places = []
    for member in group:
        at = [i for i, name in enumerate(names) if f"{len(member)}{member}E" in name]
        if len(at) != 1:
            return f"{member}: {len(at)} functions of that name"
        places += at
    between = [names[i] for i in range(min(places), max(places) + 1) if i not in places]
    return f"between them: {', '.join(between[:5])}" if between else ""


def main():
    binary = Path(sys.argv[1] if sys.argv[1:] else ROOT / "build/blood-gpu")
    code = list(images(binary))
    failed = False
    for kernel, group in GROUPS.items():
        found = max((functions(image, kernel) for image in code), key=len, default=[])
        bad = problem([name for _, name in found], group) if found else "kernel not found in the binary"
        failed |= bool(bad)
        print(f"{kernel}: {', '.join(group)}", "NOT side by side, " + bad if bad else "side by side")
    return failed


if __name__ == "__main__":
    sys.exit(main())
