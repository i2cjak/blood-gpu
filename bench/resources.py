"""Profile compiler kernels with ptxas without touching the production build."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

# Measured with CUDA 13.2 for sm_120 at revision 9637779. (registers, threads/block, entry frame)
# Use packed launches for the stages which also run one thread per block.
BASE = {
    "maps": (20, 256, 0),
    "classify": (24, 256, 40),
    "compact": (22, 256, 0),
    "keys": (18, 256, 0),
    "flagHeads": (14, 256, 0),
    "gatherHeads": (16, 256, 0),
    "linkPairs": (19, 256, 0),
    "items": (80, 64, 608),
    "lawReach": (20, 64, 0),
    "lawEdges": (32, 64, 0),
    "lawLeaves": (20, 64, 0),
    "lawResults": (32, 64, 72),
    "rebase": (14, 64, 0),
    "intern": (37, 64, 0),
    "measure": (20, 64, 0),
    "assign": (40, 64, 0),
    "signatures": (128, 64, 544),
    "parse": (64, 64, 1104),
    "spreadLayouts": (20, 64, 0),
    "publishLayouts": (10, 64, 0),
    "resolve": (64, 64, 704),
    "own": (90, 64, 928),
    "headStart": (4, 1, 0),
    "allocate": (29, 64, 144),
    "generate": (27, 64, 0),
    # One warp per function, in large programs only.
    "generateWarp": (25, 32, 0),
    "layout": (44, 256, 0),
    "publish": (34, 64, 0),
    "allocateWarp": (38, 32, 0),
    "weigh": (10, 256, 0),
    # Only for sources with raw, byte, C or block strings.
    "splitSpecial": (14, 64, 0),
    "guessSpecial": (40, 256, 104),
    "followSpecial": (48, 256, 104),
    "writeSpecial": (35, 256, 104),
    "publishReached": (46, 64, 0),
    "layoutReached": (44, 256, 0),
    "generateReached": (35, 64, 0),
    "giveErrors": (10, 64, 0),
    "takeErrors": (10, 64, 0),
    "countReferences": (16, 64, 0),
    "followReferences": (36, 256, 0),
    "seedReferences": (32, 64, 0),
    "propagateFailures": (28, 256, 0),
    "reverseReferences": (28, 128, 0),
    "cacheReferences": (23, 64, 0),
    "refer": (74, 64, 368),
    # Only for programs that clone a struct/enum containing buf/Vec.
    "markClones": (58, 64, 1008),
    "markLibraryClones": (42, 64, 688),
    "emitClones": (80, 64, 448),
    "allocateClones": (39, 32, 0),
}
# Static frame and spill bytes per direction. The same helper can be compiled
# differently under different callers. Keep budgets local to each entry.
# A row "entry" allows the kernel itself to spill. Its frame stays limited by BASE.
HELPERS = {
    "classify": {
        "entry": (40, 44),
        "_ZN6Report6reduceEii": (0, 56),
    },
    "signatures": {
        "_ZN3Job5entryEiiy": (112, 108),
        "_ZN3Job6failAtEP6ReportP5Tokeniii": (16, 12),
        "_ZN5Types4makeEiii": (24, 20),
        "_ZN6Cursor8compoundEv": (312, 148),
        "_ZN6Report6reduceEii": (8, 4),
        "_ZN3Job6sharedEii": (48, 44),
        "_ZN6Cursor4pathERi": (136, 132),
        "_ZN3Job6besideEii": (80, 80),
    },
    "parse": {
        "_ZN6Parser8distinctEi": (72, 72),
        "_Z6bracesR6Parseri": (200, 128),
        "_ZN3Job5entryEiiy": (104, 100),
        "_ZN3Job6failAtEP6ReportP5Tokeniii": (16, 12),
        "_ZN5Types4makeEiii": (24, 20),
        "_ZN5Types5substEiPKii": (64, 60),
        "_ZN6Cursor8compoundEv": (312, 148),
        "_ZN6Parser10statementsEi": (72, 72),
        "_ZN6Parser11pipeClosureEv": (56, 56),
        "_ZN6Parser13quoteTypeArgsEv": (56, 56),
        "_ZN6Parser4armsEb": (80, 80),
        "_ZN6Parser4listEi": (72, 72),
        "_ZN6Parser9quoteTypeEv": (56, 52),
        "_ZN6Parser9spliceValEv": (64, 60),
        "_ZN6Parser4stmtEi": (72, 68),
        "_ZN6Parser6quotedEi": (80, 80),
        "_ZN6Parser7closureEv": (72, 72),
        "_ZN6Parser7controlEi": (88, 84),
        "_ZN6Parser7patternEv": (104, 104),
        "_ZN6Parser7primaryEv": (112, 112),
        "_ZN6Parser8labelledEi": (88, 84),
        "_ZN6Parser8trailingEv": (64, 64),
        "_ZN6Parser8typeListEv": (56, 52),
        "_ZN6Parser9operatorsEi": (128, 128),
        "_ZN6Report6reduceEii": (8, 4),
        "_ZN3Job6sharedEii": (48, 44),
        "_ZN6Cursor4pathERi": (120, 120),
        "_ZN6Parser5typedEiib": (88, 84),
        "entry": (0, 164),
        "_ZN5Types5unifyEiiPii": (72, 68),
        "_Z15inferredLayoutsR6ParseriRiRj4Node": (0, 8),
        "_Z16forwardedLayoutsR6ParserRK4Decli": (0, 56),
        "_Z12defaultValueR6Parseri": (0, 16),
        "_Z13checkDefaultsR6ParserR4Decl": (0, 72),
        "_ZN6Parser4loopEv": (64, 64),
        "_ZN6Parser6layersEv": (144, 140),
        "_ZN6Parser6systemEv": (88, 88),
        "_ZN3Job6besideEii": (80, 80),
        "_ZN6Cursor8declaredEi": (32, 32),
        "_ZN6Parser4growEi": (64, 60),
        "_ZN6Parser7gathersEv": (24, 20),
        "_ZN6Parser7loopForEi": (112, 92),
        "_ZN6Parser6writesEi": (64, 60),
        "_ZN6Parser6openedEv": (16, 16),
    },
    "resolve": {
        "_ZN5Lower9wholeTagsEiiy": (96, 92),
        "_ZN5Lower6barredER4Decl": (48, 48),
        "_ZN5Lower4heldEi": (88, 88),
        "_ZN5Lower12enumCoverageEii": (128, 128),
        "_Z10relationalR5Loweriii": (88, 76),
        "_Z10vecElementI5LowerEiRT_i": (32, 28),
        "_Z10vecLiteralI5LowerEiRT_iii": (56, 56),
        "_Z11stdioMethodR5Loweriib": (56, 56),
        "_Z13implOperationR3Jobii": (136, 132),
        "_Z13numericMethodR5Loweriii": (72, 72),
        "_Z15expandIntrinsicI5LowerEvRT_R4DeclPKiii": (112, 108),
        "_Z16sysWrapOptionStrR5Loweri": (56, 52),
        "_Z17projectComparisonI5LowerEiRT_iiiiRi": (184, 104),
        "_Z6clonedR5Lowerii": (64, 60),
        "_Z6implOfR3Jobii": (40, 40),
        "_Z8clonableR5Loweri": (312, 100),
        "_Z8lowerBufI5LowerEbRT_R4DecliiPKi": (128, 124),
        # Long float literals only. wideBits returns before roundTail compares
        # discarded digits, so the two frames never coexist on the stack.
        "_Z8wideBitsyib": (1512, 2132),
        "_Z9roundTailyiPKcib": (912, 1296),
        "_Z9strMethodR5Lowerii": (56, 52),
        "_Z9sysMethodR5Loweriiib": (80, 76),
        "_ZN3Job5entryEiiy": (104, 100),
        "_ZN3Job6failAtEP6ReportP5Tokeniii": (16, 12),
        "_ZN5Lower10pathMemberEiiii": (216, 132),
        "_ZN5Lower10provideAllEiiiii": (344, 136),
        "_ZN5Lower11instantiateEii": (120, 36),
        "_ZN5Lower11irrefutableEii": (344, 164),
        "_ZN5Lower11isolateReadEiii": (56, 52),
        "_ZN5Lower11plainTargetEi": (48, 48),
        "_ZN5Lower12attemptBlockE4Nodeii": (160, 108),
        "_ZN5Lower12buildGenericER4Nodeii": (184, 108),
        "_ZN5Lower12inferClosureEiiPi": (112, 104),
        "_ZN5Lower13functionValueEiii": (152, 120),
        "_ZN5Lower13tupleCoverageEiy": (72, 68),
        "_ZN5Lower15indexedCopyTypeEi": (216, 80),
        "_ZN5Lower8pairArmsEi": (104, 104),
        "_ZN5Lower4deepEii": (112, 112),
        "_ZN5Lower4leafEii": (88, 84),
        "_ZN5Lower4nameEii": (72, 68),
        "_ZN5Lower4openEiPKii": (40, 40),
        "_ZN5Lower4pickEiii": (64, 56),
        "_ZN5Lower4restER4NodeiPiyij": (216, 132),
        "_ZN5Lower4wrapEii": (56, 56),
        "_ZN5Lower5alikeEiii": (248, 156),
        "_ZN5Lower5buildER4Nodei": (96, 92),
        "_ZN5Lower5deferE4Node": (136, 100),
        "_ZN5Lower5inferEiiPib": (64, 64),
        "_ZN5Lower5judgeERK8Functioniyii": (104, 100),
        "_ZN5Lower5labelEi": (48, 44),
        "_ZN5Lower5loopsER4Node": (160, 124),
        "_ZN5Lower7ownPassEi": (48, 48),
        "_ZN5Lower5matchE4Nodeii": (216, 208),
        "_ZN5Lower5namedEi": (120, 120),
        "_ZN5Lower5placeEi": (96, 84),
        "_ZN5Lower5raiseEi": (48, 44),
        "_ZN5Lower5tupleER4Nodei": (88, 88),
        "_ZN5Lower6admitsEii": (64, 64),
        "_ZN5Lower6agreedEiib": (72, 72),
        "_ZN5Lower12guardedValueEii": (136, 132),
        "_ZN5Lower6invokeEiiiiiiib": (232, 140),
        "_ZN5Lower6refineEi": (40, 36),
        "_ZN5Lower6selectEiiRi": (72, 68),
        "_ZN5Lower6unwindEib": (72, 72),
        "_ZN5Lower7attemptEiiiRiS0_": (48, 48),
        "_ZN5Lower7builtinEii": (48, 48),
        "_ZN5Lower7closureE4Nodeiibi": (152, 120),
        "_ZN5Lower7distantEiii": (96, 92),
        "_ZN5Lower7failureE4Node": (80, 80),
        "_ZN5Lower7literalEiib": (120, 116),
        "_ZN5Lower7nominalEiPi": (16, 12),
        "_ZN5Lower7patternEiiiRib": (600, 520),
        "_ZN5Lower7payloadILi16EEEiiiiii": (232, 200),
        "_ZN5Lower7payloadILi2EEEiiiiii": (168, 196),
        "_ZN5Lower7provideEiiiii": (112, 108),
        "_ZN5Lower7refinedEiiii": (72, 68),
        "_ZN5Lower7reorderEyi": (168, 84),
        "_ZN5Lower7slicingER4Node": (88, 84),
        "_ZN5Lower8constantEii": (56, 52),
        "_ZN5Lower8contractEii": (72, 68),
        "_ZN5Lower8extendedE4Nodeii": (224, 144),
        "_ZN5Lower13boundReceiverEi": (24, 24),
        "_ZN5Lower6copierEii": (120, 84),
        "_ZN5Lower8copyOpenEi": (88, 88),
        "_ZN5Lower8separateEii": (40, 40),
        "_ZN5Lower9separableEi": (40, 40),
        "_ZN5Lower8fallbackE4Nodeii": (88, 80),
        "_ZN5Lower8orderingEiii": (248, 164),
        "_ZN5Lower8pathCallEii": (184, 108),
        "_ZN5Lower9duplicateEi": (440, 104),
        "_ZN5Lower9leaveLoopER4Node": (80, 76),
        "_ZN5Lower9plainCallEiii": (104, 104),
        "_ZN5Lower9propagateE4Nodeii": (96, 84),
        "_ZN5Lower9variantOfER4Nodei": (200, 120),
        "_ZN5Types4makeEiii": (24, 20),
        "_ZN5Types5substEiPKii": (64, 60),
        "_ZN5Types5unifyEiiPii": (72, 68),
        "_ZN6Report6reduceEii": (16, 12),
        "entry": (0, 32),
        "_Z10lowerBytesI5LowerEbRT_R4Declii": (72, 68),
        "_Z10passInlineR5Lowerii": (64, 64),
        "_Z10simdMethodI5LowerEiRT_iii": (72, 68),
        "_Z12receiverArgsR5LoweriiPii": (168, 84),
        "_Z13simdOperationI5LowerEiRT_iiii": (88, 84),
        "_Z14callbackErrorsR5Lowerii": (56, 56),
        "_Z14unorderedValueR5Loweriii": (232, 148),
        "_Z5holdsR3Jobib": (152, 36),
        # Only clone() of a Vec. 384 bytes are one entry for each level of nested Vecs, up to 32.
        # Accepted as a slow path, not as a size for others.
        "_Z8cloneVecR5Loweriibb": (616, 456),
        "_Z9lowerSimdI5LowerEbRT_R4Decli": (88, 88),
        "_ZN3Job6sharedEii": (48, 44),
        "_ZN5Lower10dictionaryEiiiii": (376, 136),
        "_ZN5Lower15targetIntrinsicEii": (64, 60),
        "_ZN5Lower5copyCEiiiibiii": (264, 192),
        "_ZN5Lower5endedER9LoopScopeii": (64, 64),
        "_ZN5Lower5sizeCEiRii": (232, 132),
        "_ZN5Lower6recordER4Node": (376, 224),
        "_ZN5Lower7appliedEiii": (136, 60),
        "_ZN5Lower8targetedEi": (32, 32),
        "_ZN5Lower10targetDeadEv": (64, 60),
        "_ZN5Lower8externalEv": (0, 60),
        "_ZN5Lower10byteStringEii": (48, 44),
        "_ZN5Lower7cStringEi": (80, 76),
        "_ZN5Lower13checkRequiresEiii": (160, 156),
        "_ZN5Lower4callER4Nodei": (200, 128),
        "_ZN5Lower4partER4Node": (168, 180),
        "_ZN5Lower4wideER4NodeiPi": (456, 128),
        "_ZN5Lower5fetchEiii": (56, 56),
        "_ZN5Lower6supplyEiRii": (88, 84),
        "_ZN5Lower8standardEii": (80, 76),
        "_ZN5Lower9traitCallEiiRiiiibi": (184, 108),
        "_Z10emitLayoutR5Loweriii": (112, 100),
        "_Z11fitsLayoutsR5Loweriiy": (120, 116),
        "_Z11recordExtraR5Loweri": (96, 84),
        "_Z13naturalLayoutR5LoweriRib": (136, 132),
        "_Z16openRecordLayoutR5Loweriii": (56, 52),
        "_Z15layoutArgumentsR5LoweriPKii": (72, 68),
        "_ZN5Lower6spreadER4NodeiPiiy": (200, 120),
        "_ZN5Lower5coverEiii": (440, 336),
        "_ZN5Lower7catchesEiiiiiiRi": (176, 160),
        "_ZN3Job6besideEii": (80, 80),
        "_ZN5Lower4headEi": (200, 116),
        "_ZN5Lower6nestedEi": (184, 112),
        "_ZN5Lower7outsideEi": (8, 4),
        "_Z12clonableKindR5Loweri": (440, 100),
        "_Z4growI5LowerEiRT_RK4Node": (48, 44),
        "_Z6gatherI5LowerEiRT_RK4Nodei": (64, 64),
        "_Z7vecItemI5LowerEiRT_": (32, 32),
        "_ZN5Lower11coercePlaceEii": (48, 48),
        "_ZN5Lower6handedEii": (48, 44),
        "_ZN5Lower8overListER4Node": (184, 140),
        "_Z13quoteCallArgsR5Loweriiiiii": (112, 112),
        "_Z9quoteExprR5Lower4Node": (88, 88),
        "_Z9quoteWalkR5Loweriiiii": (112, 112),
        "_Z9cloneDeepR5Loweriii": (232, 152),
    },
    "own": {
        "_ZN5Owner5plainEi": (32, 32),
        "_ZN5Owner6recallEii": (96, 96),
        "_ZN5Owner4walkEibPK6Holderi": (80, 76),
        "_ZN5Owner8declaredEibPK6Holderi": (104, 84),
        "_ZN5Owner5learnEi": (400, 136),
        "_ZN5Owner6storesEiP8Learningi": (72, 72),
        "_ZN3Job6failAtEP6ReportP5Tokeniii": (16, 12),
        "_ZN6Report6reduceEii": (8, 4),
        "_ZN5Owner11copiesPartsEii": (120, 120),
        "_ZN5Owner6leavesEii": (64, 64),
        "_ZN5Owner6linearEii": (56, 52),
    },
    "emitClones": {
        "_Z12clonableKindR5Loweri": (440, 100),
        "_Z9cloneDeepR5Loweriii": (232, 152),
        "_ZN3Job6failAtEP6ReportP5Tokeniii": (16, 12),
        "_ZN5Lower7nominalEiPi": (16, 16),
        "_ZN5Lower8copyOpenEi": (88, 88),
        "_ZN5Lower9duplicateEi": (440, 104),
        "_ZN5Types4makeEiii": (16, 16),
        "_ZN5Types5substEiPKii": (64, 60),
        "_ZN6Report6reduceEii": (8, 4),
    },
    "markClones": {
        "_ZN5Types4makeEiii": (24, 20),
        "_ZN5Types5substEiPKii": (64, 60),
    },
    "markLibraryClones": {
        "_ZN5Types4makeEiii": (24, 20),
        "_ZN5Types5substEiPKii": (64, 60),
    },
}


def warp_ceiling(regs, threads):
    # cuda_occupancy.h register model, four partitions, 256-register units.
    per_warp = ((regs * 32 + 255) // 256) * 256
    warps = (threads + 31) // 32
    available = min(48, 4 * (16384 // per_warp))
    return min(24, available // warps) * warps


def parse(log):
    rows = {}
    for section in log.split("Compiling entry function '")[1:]:
        symbol, arch = re.match(r"([^']+)' for '([^']+)'", section).groups()
        if arch != "sm_120":
            raise ValueError(f"unsupported target {arch}")
        if symbol.startswith("_ZN3cub"):
            continue
        match = re.match(r"_Z(\d+)(.*)", symbol)
        name = match[2][:int(match[1])] if match else symbol
        if name in rows:
            raise ValueError(f"ambiguous kernel {name}")
        frames = {}
        for part in section.split("Function properties for ")[1:]:
            fn, stats = part.split("\n", 1)
            values = re.match(r"\s*(\d+) bytes stack frame, (\d+) bytes spill stores, (\d+) bytes spill loads", stats)
            if not values:
                raise ValueError(f"missing frame statistics for {fn}")
            frames[fn.strip()] = list(map(int, values.groups()))
        regs = int(re.search(r"Used (\d+) registers", section)[1])
        smem = re.search(r"(\d+) bytes smem", section)
        rows[name] = dict(regs=regs, shared=int(smem[1]) if smem else 0,
                          entry=frames.pop(symbol), helpers=frames)
    return rows


def check(rows):
    failures = []
    for name in sorted(BASE.keys() - rows.keys()):
        failures.append(f"{name} missing")
    for name, row in rows.items():
        if name not in BASE:
            failures.append(f"{name} needs a resource baseline")
            continue
        regs, threads, limit = BASE[name]
        ceiling = warp_ceiling(row["regs"], threads)
        row.update(threads=threads, warp_ceiling=ceiling)
        print(f"{name:14} {row['regs']:3} regs ({row['regs']-regs:+3})  "
              f"{ceiling:2}/48 warps  {row['entry'][0]:4} B entry frame")
        if ceiling < warp_ceiling(regs, threads) or row["regs"] > regs + 8:
            failures.append(f"{name} register pressure increased from {regs} to {row['regs']}")
        if row["shared"] > {"layout": 1184, "generate": 288, "followSpecial": 4, "layoutReached": 1184, "generateReached": 288,
                             "followReferences": 1200, "cacheReferences": 292, "propagateFailures": 24}.get(name, 0):
            failures.append(f"{name} shared memory grew to {row['shared']} bytes")
        for fn, actual in {"entry": row["entry"], **row["helpers"]}.items():
            frame, spill = HELPERS.get(name, {}).get(fn, (0, 0))
            if fn == "entry":
                frame = limit
            budget = [frame, spill, spill]
            if any(a > b for a, b in zip(actual, budget)):
                failures.append(f"{name} {fn} frame/store/load {actual} exceeds {budget}")
    return failures


def main():
    build = Path("build")
    build.mkdir(exist_ok=True)
    report = build / "resources.json"
    report.unlink(missing_ok=True)
    start = time.monotonic()
    with tempfile.TemporaryDirectory(dir=build) as tmp:
        def compile_unit(unit):
            cmd = [*sys.argv[1:], "--ptxas-options=-v", "-c", f"src/{unit}.cu",
                   "-o", f"{tmp}/{unit}.o"]
            result = subprocess.run(cmd, env=dict(os.environ, TMPDIR=os.path.abspath(tmp)),
                                    capture_output=True, text=True)
            log = result.stdout + result.stderr
            (build / f"{unit}.ptxas.log").write_text(log)
            if result.returncode:
                sys.exit(log)
            return parse(log)

        with ThreadPoolExecutor(2) as pool:
            front, compiler = pool.map(compile_unit, ["front", "compiler"])
    if front.keys() & compiler.keys():
        sys.exit("duplicate kernel names across translation units")
    rows = front | compiler
    elapsed = time.monotonic() - start
    failures = check(rows)
    report.write_text(json.dumps(dict(kernels=rows, failures=failures, seconds=elapsed), indent=2) + "\n")
    print(f"nvcc parallel compile {elapsed:.2f}s, {report}")
    if failures:
        sys.exit("\n".join(failures))


if __name__ == "__main__":
    main()
