"""python3 tests/deriver_json.py --blood-only [--filter TEXT] [--record]
bench/gpu.sh check python3 tests/deriver_json.py [--gpu build/blood-gpu] [--filter TEXT] [--recorded]
@derive(std.Json) and @derive(bind.Pack) on types of upstream's own apps and packages.
The declarations are read from ref/blood, so they are never a copy that grows old. Of their derives only Json, Pack
and Copy stay: a fault in another deriver does not belong here. Blood --dev and --release must both print the
lines of tests/deriver_json.expected before the GPU is asked; then the GPU's program must do the same.
--recorded trusts that file and does not ask Blood, so the GPU is held only for its own part. --record writes it anew:
read the difference against the rules at the trait std.Json before you commit it.
"""
import argparse
import os
import re
import subprocess as sp
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GIT = sp.run(["git", "-C", ROOT, "rev-parse", "--path-format=absolute", "--git-common-dir"], capture_output=True, text=True, check=True)
SHARED = Path(GIT.stdout.strip()).parent
BLOOD = SHARED / ".local" / "blood"
SOURCE = SHARED / "ref" / "blood"
STD = SOURCE / "std"
EXPECTED = Path(__file__).with_suffix(".expected")
# Without these Blood keeps its cache in the home folder or in /tmp.
CACHES = dict(os.environ, BLOOD_CACHE_DIR=str(SHARED / ".local/cache/blood"), XDG_CACHE_HOME=str(SHARED / ".local/cache"), TMPDIR=str(SHARED / ".local/tmp"))
KEPT = {"Json": "std.Json", "Pack": "bind.Pack", "Copy": "Copy"}


def take(path, *names):
    """The declarations of these names in one upstream file. "impl X" is the impl for X, "fn X" a function."""
    lines = (SOURCE / path).read_text().split("\n")
    out = []
    for name in names:
        kind, _, rest = name.rpartition(" ")
        word = re.escape(rest)
        head = {"impl": rf"impl (?:std\.Json|bind\.Pack) for {word} ", "fn": rf"(?:pub |priv )?fn {word}[<(]"}.get(
            kind, rf"(?:pub |priv )?(?:struct|enum|const) {word}[ :]")
        found = [i for i, line in enumerate(lines) if re.match(head, line)]
        assert len(found) == 1, f"{path}: {name} is declared {len(found)} times"
        at = end = found[0]
        while lines[at - 1].startswith(("@", "///")):
            at -= 1
        # One line, or up to the brace in the first column.
        if lines[end].count("{") != lines[end].count("}"):
            while not lines[end].startswith("}"):
                end += 1
        for line in lines[at:end + 1]:
            if line.lstrip().startswith("//"):
                continue
            if line.startswith("@derive("):
                left = [KEPT[w] for w in (x.strip().split(".")[-1] for x in line[8:line.rindex(")")].split(",")) if w in KEPT]
                line = f"@derive({', '.join(left)})" if left else ""
            out.append(line)
    return "\n".join(x for x in out if x) + "\n"


SHOW = 'fn show(s: str) needs { std.sys.Stdio } { try { std.sys.Stdio.write_out("${s}\\n")? } catch { _ => {} } }\n'


def quoted(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("$", "$$").replace("\n", "\\n").replace("\t", "\\t") + '"'


def main_of(lines):
    return "pub fn main() -> u8 needs { std.sys.Stdio } {\n" + "".join(f"    {x}\n" for x in lines) + "    42\n}\n"


def encode(types, value, name, pretty=False):
    """Prints value as JSON."""
    how = "encode_pretty" if pretty else "encode"
    return types + SHOW + main_of([f"let v: {name} = {value}", f"show(std.json.{how}<{name}>(v))"])


def decode(types, name, *texts):
    """Decodes each text and prints it encoded again, or what Bad says about it."""
    again = (f"fn again(text: str) -> str {{\n    try {{\n        let v: {name} = std.json.decode<{name}>(text)?\n"
             f"        std.json.encode<{name}>(v)\n    }} catch {{\n        std.json.Bad {{ at, field, expected, found }} =>"
             f" std.json.Bad.format(std.json.Bad {{ at, field, expected, found }}),\n    }}\n}}\n")
    return types + SHOW + again + main_of([f"show(again({quoted(t)}))" for t in texts])


PACKED = take("pkg/core/identity.blood", "fn packed", "DEFAULT_UNPACK_MAX_BYTES", "fn unpacked", "fn unpacked_within")
ROW = '''fn row(bytes: [u8]) -> str {
    let out: str = ""
    for b in bytes { out.push("${b} ") }
    out
}
'''


def pack(types, value, name):
    """Prints the bytes of value, then whether they read back to the same bytes."""
    return types + PACKED + ROW + SHOW + main_of([
        f"let v: {name} = {value}", "let bytes = packed(v)", "show(row(bytes.view_of()))",
        f"let same: bool = try {{ let w: {name} = unpacked<{name}>(bytes.view_of())?; row(packed(w).view_of()) == row(bytes.view_of()) }} catch {{ Malformed {{ .. }} => false }}",
        'show("$same")'])


def unpack(types, name, *messages):
    """Reads each message; prints its bytes when packed again, or the offset that is malformed."""
    again = (f"fn again(bytes: [u8]) -> str {{\n    try {{\n        let v: {name} = unpacked<{name}>(bytes)?\n"
             f"        row(packed(v).view_of())\n    }} catch {{\n        Malformed {{ at }} => \"malformed at $at\",\n    }}\n}}\n")
    lines = []
    for i, m in enumerate(messages):
        lines += [f"let m{i}: Vec<u8> = [{', '.join(map(str, m))}]", f"show(again(m{i}.view_of()))"]
    return types + PACKED + ROW + SHOW + again + main_of(lines)


BT = take("apps/blood-tools/main.blood", "StatusRow") + take("apps/blood-tools/main/shim_status.blood", "StatusDoc")
BT_BACK = take("apps/blood-tools/blood_tools_tests.blood", "JsonToolRow", "JsonStatus")
BASE = take("apps/bbench/baseline.blood", "BaselineStats", "BaselineRow", "BaselineDoc")
INGEST = take("apps/bbench/baseline.blood", "IngestLine")
T = "apps/bbench/types.blood"
MUX = take(T, "HwMuxStatus", "fn HwMuxStatus.as_str", "fn HwMuxStatus.parse", "impl HwMuxStatus")
SAMPLE = MUX + take(T, "Sample")
STATS = take(T, "TimeStats")
WELCH = take(T, "WelchTest")
BINARY = take(T, "BinaryMeta")
COMPARE = take(T, "ComparisonStatus", "fn ComparisonStatus.as_str", "fn ComparisonStatus.parse", "impl ComparisonStatus",
               "ComparisonDirection", "fn ComparisonDirection.as_str", "fn ComparisonDirection.parse", "impl ComparisonDirection",
               "ComparisonRow", "ComparisonReport")
COMMAND = SAMPLE + STATS + WELCH + BINARY + take(T, "HwStats", "ParityRecord", "ResourceStats", "CommandReport")
SUITE = COMMAND + COMPARE + take(T, "RUNNER_POLICY_VERSION", "HostInfo", "ConfigSummary", "SuiteReport")
BDEV = take("apps/bdev/main.blood", "BuildProfile", "VerifyMode", "SmokeStatus", "VerifyStage", "VerifyReceipt", "StageRun")
SNAP = take("apps/bdev/release/snapshot.blood", "SnapCompiler", "SnapManifest")
LOCK = take("pkg/proto/gen/lock.blood", "LockRange", "LockField", "LockMessage", "LockEnumValue", "LockEnum", "LockMethod",
            "LockService", "LockFile", "ProtoLockWire")
PROBLEM = take("pkg/http/app/problem.blood", "ProblemDetails") + take("pkg/http/problem_tests.blood", "ProbWithExt")
MCP = take("pkg/mcp/types.blood", "Tool.Annotations", "Resource", "Prompt.Argument", "Prompt")
CRITIC = take("pkg/audio/verify/critic.blood", "CriticReport", "CriticReportJson")
OBJECT = take("pkg/grammar/object_tests.blood", "ObjectRoute", "ObjectShipment", "ObjectAddress", "ObjectDepot", "ObjectMove", "ObjectEvent")

ROW_RG = 'StatusRow { standard: "rg", blood: "bgrep", tier: "ready", installed: true, shimmed: false, fallbacks: 3 }'
DOC = 'StatusDoc { version: "1.2", dir: "/tmp/bt\\tdir\\nline \\"q\\" \\\\back", log: "", tools: [' + ROW_RG + "] }"
SAMPLE_0 = ("Sample { round: 1, seq: 0, wall_ns: 18446744073709551615, peak_rss_bytes: 4096, user_ns: 7, sys_ns: 0, minor_faults: .Some(12), "
            "major_faults: .None, voluntary_csw: .Some(0), involuntary_csw: .None, exit_code: -9 }")
STATS_0 = ("TimeStats { runs: 3, median_s: 0.25, mad_s: 0.0, ci95_low_s: 0.1, ci95_high_s: 1.5, mean_s: 0.3333333333333333, stddev_s: 1.0e-9, "
           "min_s: 0.1, max_s: 2.0, iqr_s: 0.5, p25_s: 0.125, p75_s: 0.625, p95_s: 1.75, cv_pct: 12.5, outliers_low: 0, outliers_high: 1 }")
WELCH_0 = "WelchTest { t_stat: -2.5, df: 17.25, p_value: 1.0e-7, significant: true, n_a: 10, n_b: 11 }"
COMMAND_0 = ('CommandReport { index: 1, name: "a", command: "a --b", is_baseline: false, disqualified: false, '
             'parity: ParityRecord { checked: true, status: "ok", matches_baseline: true, exit_code: 0, stdout_bytes: 5, stdout_blake3: "ab", sorted: false, reason: "" }, '
             f'binary: .None, stats: {STATS_0}, '
             'resources: ResourceStats { peak_rss_median_bytes: 1, peak_rss_kib: 1.5, peak_rss_mib: 0.5, peak_rss_min_bytes: 1, peak_rss_max_bytes: 2, max_rss_kb: 2.0, '
             'user_median_ms: 0.1, sys_median_ms: 0.2, minor_faults_median: .Some(4), major_faults_median: .None, voluntary_csw_median: .None, involuntary_csw_median: .None }, '
             'speedup: .Some(.Inconclusive { ratio: 1.01, ci_lo: 0.9, ci_hi: 1.1, reason: .OverlappingCi }), '
             f'welch: .Some({WELCH_0}), warnings: ["w"], samples: [{SAMPLE_0}], bytes: .Some(1024), samples_s: [0.25, 0.5] }}')
COMPARE_0 = ('ComparisonReport { baseline: "b.json", fail_on_regression_pct: .Some(5.0), regressions: 1, failed: true, rows: [ComparisonRow { index: 0, name: "x", '
             'status: .MissingBaseline, baseline_median_s: 0.0, current_median_s: 1.5, ratio: 1.0, ci_lo: 0.5, ci_hi: 2.0, significant: false, delta_pct: -3.25, '
             'direction: .Mixed, regression: true, verdict: "mixed / inconclusive" }] }')
SUITE_0 = ('SuiteReport { schema: "bbench.v1", version: "0", host: HostInfo { os: "linux", kernel: "7", arch: "x86_64", cpu: "c", cores: 8, smt_active: .Some(true) }, '
           'config: ConfigSummary { warmup: 1, runs: 2, order: "abba", seed: .None, shell: "none", verify: true, verify_sort: false, ignore_failure: false, cwd: .Some("/"), '
           f'stdin_file: .None, tier: .Some("unchecked") }}, parity_checked: true, parity_ok: true, results: [{COMMAND_0}], comparison: .Some({COMPARE_0}), caveats: ["c"] }}')
LOCK_0 = ('ProtoLockWire { version: 1, digest: "d", files: [LockFile { path: "a.proto", package: "p", syntax: "proto3", imports: ["b.proto"], public_imports: [], '
          'enums: [LockEnum { full_name: "p.E", name: "E", allow_alias: false, values: [LockEnumValue { name: "NEG", number: -1 }], reserved_ranges: [LockRange { start: -5, end: 9 }], reserved_names: [] }], '
          'messages: [LockMessage { full_name: "p.M", name: "M", fields: [LockField { name: "f", number: 1, type_name: "string", label: "map", map_key: "k", json_name: "f", packed: .Some(false) }], '
          'reserved_ranges: [], reserved_names: ["old"], deprecated: true }], services: [LockService { full_name: "p.S", name: "S", methods: [LockMethod { name: "G", input: "I", output: "O", client_streaming: false, server_streaming: true }] }] }] }')
ROW_TEXT = '{"standard":"rg","blood":"b","tier":"t","installed":true,"shimmed":false,"fallbacks":1}'
SAMPLE_TEXT = '{"round":1,"seq":2,"wall_ns":3,"peak_rss_bytes":4,"user_ns":5,"sys_ns":6,"exit_code":-7'
DEPOT = '{"id":1,"city":"x"'

CORE_ID = "pkg/core/identity.blood"
IDS = take(CORE_ID, "DefId", "ContentDigest")
KEYS = IDS + take(CORE_ID, "Subject", "InputKind", "InputKey")
SNAPSHOT = IDS + take("pkg/core/snapshot.blood", "SnapshotId", "CheckoutGen", "PublishFence", "DefEvent")
QUERY = KEYS + take("pkg/core/query.blood", "Phase", "Product", "Facet", "OutputKey", "Selector", "Presence", "Read", "Answer", "Output")
PATHS = take("pkg/core/assets.blood", "WorkspacePath", "fn WorkspacePath.parse", "impl WorkspacePath", "Stability", "FileMode", "AssetKind", "AssetSpec", "AssetEntry")
STORE = SNAPSHOT + PATHS + take("pkg/core/store.blood", "Parents", "WorkspaceImage", "Snapshot", "DefName", "DraftId", "Birth", "DraftTarget", "DefDraft", "EditOp")
DIGEST = "ContentDigest { a: 1, b: 127, c: 128, d: 18446744073709551615 }"
EDITS = ('[.CreateDef { birth: .Fresh(DraftId { index: 300 }), name: DefName { pkg: "p", ns: "", label: "l" }, body: DefDraft { form: [1, 255], slots: [.Bound(DefId { hi: 1, lo: 2 }), .Local(DraftId { index: 0 })] } }, '
         ".DeleteDef(DefId { hi: 3, lo: 4 }), .PutAsset { spec: AssetSpec { path: WorkspacePath.parse(\"a/b\") ?? WorkspacePath { raw: \"\" }, kind: .Binary, mode: .Symlink, stability: .HostVolatile }, bytes: [] }]")

# The decoder of a record tries its fields in order, each inside the condition of the one before, and an enum
# puts each variant behind the else of the one before. Both are written flat, see writeStmts in src/plan_text.cuh.
TRIAL = take("apps/bdev/bench/io_uring/report.blood", "IuTrial")
TRIAL_JSON = ('{"workload":"w","conns":1,"threads":2,"streams":3,"warmup":4,"requests":5,"completed":6,"errors":7,"elapsed_ns":1.5,"rps":2.5,"p50_us":3.5,'
              '"p95_us":4.5,"p99_us":5.5,"min_us":6.5,"max_us":7.5,"digest":"d","expected_digest":"e","outcome":"o","parity_ok":true,"error":null,"round":8,'
              '"client_rc":9,"requested_backend":"r","actual_backend":"a","server_alive":true,"fd_inspected":false,"backend_verified":true,"uring_fds":10,'
              '"epoll_fds":11,"peak_rss_mib":12.5}')
WIDE = "@derive(std.Json)\nstruct Wide {\n" + "".join(f"    f{i}: {('u64', 'str', 'bool', 'Option<u64>')[i % 4]},\n" for i in range(128)) + "}\n"
WIDE_JSON = "{" + ",".join(f'"f{i}":' + (str(i), f'"t{i}"', "true", str(i))[i % 4] for i in range(128)) + "}"
MIXED = "@derive(std.Json)\nstruct Mixed {\n" + "".join(f"    f{i}: {('Option<u64>', 'u64', 'str', 'u64 = 7')[i % 4]},\n" for i in range(60)) + "}\n"
MIXED_JSON = "{" + ",".join(f'"f{i}":' + (str(i), str(i), f'"t{i}"', str(i))[i % 4] for i in range(60)) + "}"
MANY = "@derive(std.Json)\nenum Many {\n" + "".join(f"    V{i}" + (f" {{ n: u64, s{i}: str }}" if i % 2 else "") + ",\n" for i in range(60)) + "}\n"
FLOATS = """@derive(std.Json)
struct Floats {
    a: f64 = 0.0, b: f64 = 0.1, c: f64 = -2.5e-3, d: f64 = 1_000.5, e: f64 = 1.0f64, f: f32 = 0.1, g: f32 = 0.1f32,
    h: f64 = 123456789.123456789, i: f64 = 1.7976931348623157e308, j: f64 = -0.0,
}
"""

PROGRAMS = {
    "tools_row": encode(BT, ROW_RG, "StatusRow"),
    "tools_doc": encode(BT, DOC, "StatusDoc"),
    "tools_doc_pretty": encode(BT, DOC, "StatusDoc", True),
    "tools_doc_empty_pretty": encode(BT, 'StatusDoc { version: "", dir: "", log: "", tools: [] }', "StatusDoc", True),
    "tools_doc_read": decode(BT, "StatusDoc", '{"version":"1","dir":"d\\u00e9\\n","log":"l","tools":[' + ROW_TEXT + "," + ROW_TEXT + "]}"),
    "tools_back_read": decode(BT_BACK, "JsonStatus", "{}", ' { "tools" : [ { } , {"fallbacks":9} ] , "other" : [1,{"a":null}] } '),
    "tools_doc_bad": decode(BT, "StatusDoc", "", "[]", "{}", '{"version":"1","dir":"d","log":"l"}', '{"version":1}', '{"version":"1","version":"2"}',
                            '{"version":"1","dir":"d","log":"l","tools":[{}]}', '{"version":"1","dir":"d","log":"l","tools":[' + ROW_TEXT + "]",
                            '{"version":"1","dir":"d","log":"l","tools":[]} x', '{"version":"1" "dir":"d"}'),
    "tools_row_bad": decode(BT, "StatusRow", ROW_TEXT.replace("true", "1"), ROW_TEXT.replace(":1}", ":-1}"), ROW_TEXT.replace(":1}", ":1.5}"),
                            ROW_TEXT.replace(":1}", ":18446744073709551616}"), ROW_TEXT.replace(":1}", ":null}"), ROW_TEXT.replace('"rg"', '"r\\q"')),
    "trial_read": decode(TRIAL, "IuTrial", TRIAL_JSON, TRIAL_JSON.replace('"rps":2.5,', ''), TRIAL_JSON.replace(",", " , "), TRIAL_JSON.replace("true", "1"), TRIAL_JSON[:-1]),
    "wide_read": decode(WIDE, "Wide", WIDE_JSON, WIDE_JSON.replace('"f100":100,', ''), WIDE_JSON.replace('"f3":3,', ''), WIDE_JSON.replace('"f127":127', '"f127":"x"')),
    "mixed_read": decode(MIXED, "Mixed", MIXED_JSON, MIXED_JSON.replace('"f3":3,', '').replace('"f56":56,', ''), MIXED_JSON.replace('"f57":57,', ''), MIXED_JSON.replace('"f30":"t30"', '"f30":30'),
                         MIXED_JSON.replace('"f1":1,', '').replace('}', ',"f1":5}'), MIXED_JSON.replace('}', ',"f9":9}')),
    "many_read": decode(MANY, "Many", '"V0"', '"V58"', '{"V59":{"n":1,"s59":"x"}}', '{"V1":{"s1":"x","n":1}}', '"V59"', '{"V3":{"n":1}}'),
    "float_defaults": decode(FLOATS, "Floats", "{}", '{"b":2,"g":0.5}'),
    "bench_baseline_default": encode(BASE, "BaselineDoc {}", "BaselineDoc"),
    "bench_baseline_read": decode(BASE, "BaselineDoc", '{"schema":"bbench.v1","host":{"os":"x"},"results":[{"name":"a","stats":{"median_s":0.5,"runs":3,"p25_s":1},"samples_s":[1,2.5e-3]},{}]}'),
    "bench_baseline_bad": decode(BASE, "BaselineDoc", '{"results":{}}', '{"results":[{"stats":null}]}', '{"results":[{"samples_s":[1,"2"]}]}', '{"results":[{"index":-1}]}', '{"schema":"a"'),
    "bench_ingest_read": decode(INGEST, "IngestLine", '{"name":"a","wall_ns":5,"exit_code":-2147483648,"digest":null}', "{}"),
    "bench_ingest_bad": decode(INGEST, "IngestLine", '{"exit_code":2147483648}', '{"wall_ns":"5"}', '{"name":null}', '{"wall_ns":1,"wall_ns":1}'),
    "bench_stats": encode(STATS, STATS_0, "TimeStats"),
    "bench_welch_pretty": encode(WELCH, WELCH_0, "WelchTest", True),
    "bench_sample": encode(SAMPLE, SAMPLE_0, "Sample"),
    "bench_sample_read": decode(SAMPLE, "Sample", SAMPLE_TEXT + "}", SAMPLE_TEXT + ',"hw_mux_status":"scaled","page_faults":8,"predecessor":1,"minor_faults":2}'),
    "bench_sample_bad": decode(SAMPLE, "Sample", SAMPLE_TEXT + ',"hw_mux_status":"odd"}', SAMPLE_TEXT + ',"hw_mux_status":null}', SAMPLE_TEXT.replace('"seq":2,', "") + "}", SAMPLE_TEXT),
    "bench_binary_pretty": encode(BINARY, 'BinaryMeta { path: "/b", format: "elf", arch: "x", file_bytes: 9, stripped_bytes: 8, text_bytes: 7, is_stripped: false, linkage: "static", '
                                  'needed_libs: ["libc.so.6", "libm.so.6"], zmm_insns: .Some(0) }', "BinaryMeta", True),
    "bench_compare": encode(COMPARE, COMPARE_0, "ComparisonReport"),
    "bench_command": encode(COMMAND, COMMAND_0, "CommandReport"),
    "bench_suite_pretty": encode(SUITE, SUITE_0, "SuiteReport", True),
    "bdev_enums": encode(BDEV, 'VerifyReceipt { blood: "b", mode: .WithScrub, passed: 1, failed: 0, total_ms: 2, stages: [VerifyStage { target: "t", stage: "s", ok: true, exit_code: 255, elapsed_ms: 1, summary: "" }] }', "VerifyReceipt"),
    "bdev_enum_read": decode(BDEV, "SmokeStatus", '"Passed"', '"NotRun"', '"passed"', "1", '{"Failed":{}}', '{"Failed":1}', "null"),
    "snap_deny_unknown": decode(SNAP, "SnapManifest", '{"schema_version":1,"id":"i","compiler":{"version":"v","hash":"h"},"packages":{"b":"1","a":[2,null]}}',
                                '{"schema_version":1,"id":"i","extra":0}', '{"schema_version":1,"id":"i","compiler":{"version":"v","hash":"h","more":1},"packages":null}',
                                '{"schema_version":1,"id":"i","compiler":{"version":"v"}}'),
    "proto_lock": encode(LOCK, LOCK_0, "ProtoLockWire"),
    "proto_lock_pretty": encode(LOCK, LOCK_0, "ProtoLockWire", True),
    "proto_lock_bad": decode(LOCK, "LockRange", '{"start":-9223372036854775808,"end":9223372036854775807}', '{"start":-9223372036854775809,"end":0}', '{"start":0}', '{"start":0,"end":true}'),
    "http_problem": encode(PROBLEM, 'ProblemDetails { kind: "k", status: .Some(404) }', "ProblemDetails"),
    "http_flatten": encode(PROBLEM, 'ProbWithExt { problem: ProblemDetails { title: "t" }, item_id: 7 }', "ProbWithExt"),
    "http_flatten_read": decode(PROBLEM, "ProbWithExt", '{"item_id":1,"type":"k","status":65535,"detail":"d"}', '{"type":"k"}', '{"item_id":1,"status":65536}', '{"item_id":1,"kind":"x"}'),
    "mcp_camel_case": encode(MCP, 'Resource { uri: "u", name: "n", mime_type: .Some("text/plain"), size: .Some(3) }', "Resource"),
    "mcp_camel_read": decode(MCP, "Tool.Annotations", '{"readOnlyHint":true,"read_only_hint":false}', '{"readOnlyHint":1}', "{}"),
    "mcp_prompt": encode(MCP, 'Prompt { name: "p", arguments: [Prompt.Argument { name: "a", required: .Some(false) }] }', "Prompt"),
    "audio_f32": encode(CRITIC, "CriticReport { bars: 2, sub_spread_db: 0.1, bar_env_corr: .None, sharp_transients: 1 }", "CriticReport"),
    "audio_raw": encode(CRITIC, 'CriticReportJson { bars: 2, sub_spread_db: "1.50", bar_env_corr: "null", sharp_transients: 1 }', "CriticReportJson"),
    "audio_raw_read": decode(CRITIC, "CriticReportJson", '{"bars":1,"sub_spread_db":[1, 2],"bar_env_corr":{"a":1},"sharp_transients":0}', '{"bars":1,"sub_spread_db":,"bar_env_corr":1,"sharp_transients":0}'),
    "object_snake_enum": decode(OBJECT, "ObjectRoute", '"local"', '"air_mail"', '"AirMail"'),
    "object_patch": decode(OBJECT, "ObjectShipment", '{"label":"a"}', '{"label":"a","delta":null,"route":"air_mail"}', '{"label":"a","delta":-5,"weight":0,"codes":["x"]}',
                           '{"label":"a","weight":256}', '{"label":"a","delta":40000}', '{"label":"a","no":1}', '{"label":"a","route":"sea"}'),
    "object_flatten": decode(OBJECT, "ObjectDepot", DEPOT + "}", DEPOT + ',"note":null}', DEPOT + ',"note":"n","z":1}', '{"id":1}', DEPOT + ',"city":"y"}'),
    "object_tagged": decode(OBJECT, "ObjectMove", '{"kind":"park"}', '{"kind":"move_by","x":-128,"y":1}', '{"y":1,"x":2,"kind":"move_by"}', '{"kind":"fly"}', '{"x":1}', '{"kind":"park","x":1}', '{"kind":"move_by","x":1}'),
    "object_variants": decode(OBJECT, "ObjectEvent", '"Ready"', '{"Arrived":{"id":3}}', '{"Flag":{"0":true,"1":4}}', '{"Flag":[true,4]}', '{"Arrived":{"id":3,"x":1}}', '{"Arrived":{"id":3},"Ready":{}}', '"Arrived"'),
    "core_digest": pack(IDS, DIGEST, "ContentDigest"),
    "core_fence": pack(SNAPSHOT, f"PublishFence {{ scope: {DIGEST}, head: SnapshotId {{ root: {DIGEST} }}, generation: CheckoutGen {{ value: 16384 }}, exact: {DIGEST} }}", "PublishFence"),
    "core_events": pack(SNAPSHOT, f"[.Create(DefId {{ hi: 1, lo: 2 }}), .Rename {{ id: DefId {{ hi: 0, lo: 300 }}, before: {DIGEST}, after: {DIGEST} }}, .Delete(DefId {{ hi: 5, lo: 6 }})]", "Vec<DefEvent>"),
    "core_input_key": pack(KEYS, f"InputKey {{ subject: .Asset({DIGEST}), kind: .Parameter, argument: .Some({DIGEST}) }}", "InputKey"),
    "core_read": pack(QUERY, f"Read {{ selector: .Output(OutputKey {{ provider: Product {{ subject: .Member(DefId {{ hi: 1, lo: 2 }}), phase: .CountedUnit }}, facet: .TestManifest }}), seen: .Present({DIGEST}) }}", "Read"),
    "core_output": pack(QUERY, "Output { facet: .Body, answer: .Failed([0, 128, 255]) }", "Output"),
    "core_snapshot": pack(STORE, f"Snapshot {{ image: WorkspaceImage {{ definitions: {DIGEST}, bindings: {DIGEST}, assets: {DIGEST} }}, indexes: {DIGEST}, parents: .Merge {{ left: SnapshotId {{ root: {DIGEST} }}, right: SnapshotId {{ root: {DIGEST} }} }} }}", "Snapshot"),
    "core_edits": pack(STORE, EDITS, "Vec<EditOp>"),
    "core_def_id_bad": unpack(IDS, "DefId", [1, 2], [128, 1, 2], [1], [], [1, 2, 3], [128], [128, 0, 2], [255] * 9 + [1, 0], [255] * 9 + [2, 0], [255] * 11),
    "core_enum_bad": unpack(KEYS, "InputKey", [0, 1, 2, 0, 0], [5, 1, 2, 0, 0], [0, 1, 2, 8, 0], [0, 1, 2, 0, 2], [0, 1, 2, 7, 1, 1, 2, 3, 4], [0, 1, 2, 7, 1, 1, 2, 3], [0, 1, 2, 0, 0, 0]),
    "core_list_bad": unpack(STORE, "DefDraft", [2, 7, 8, 1, 1, 9], [2, 7], [0, 0], [0, 200, 1], [255] * 9 + [1], [1, 7, 1, 2, 0]),
    "core_path_bad": unpack(IDS + PATHS, "AssetSpec", [3, 97, 47, 98, 0, 1, 0], [3, 97, 47, 47, 0, 1, 0], [1, 255, 0, 0, 0], [1, 97, 2, 0, 0], [1, 97, 0, 3, 0]),
}


def observe(binary):
    try:
        r = sp.run([binary], capture_output=True, timeout=20)
    except sp.TimeoutExpired:
        return "no end after 20 s", b"", b""
    return r.returncode, r.stdout, r.stderr


def oracle(job):
    folder, mode = job
    work = folder / mode
    work.mkdir()
    (work / "main.blood").write_text((folder / "main.blood").read_text())
    (work / "package.blood").write_text('Package { name: "d" }\n')
    sp.run(["git", "init", "-q", work], check=True)
    r = sp.run([BLOOD, "--db", "s", "build", f"--{mode}", "main", "-o", "out"], cwd=work, env=CACHES, capture_output=True, text=True)
    return ("REFUSED", r.stdout + r.stderr, b"") if r.returncode else observe(work / "out")


def expected():
    """name: what the program prints. Every program also ends with 42 and leaves stderr empty."""
    parts = re.split(r"^## (\w+)\n", EXPECTED.read_text(), flags=re.M) if EXPECTED.exists() else [""]
    return dict(zip(parts[1::2], parts[2::2]))


def short(answer):
    code, out, err = answer
    return str(out)[-600:] if code == "REFUSED" else f"{code} {out.decode(errors='replace')[:400]!r} {err.decode(errors='replace')[:200]!r}"


# The std compiled here is 0.0.27, the reference compiler carries that of 0.0.26. A missing comma is now
# reported at the next key, as std/json/derive_fields_tests.blood asks, and was at the space before it.
NEWER = {"tools_doc_bad": ("found Token.Str at byte 14\n", "found Token.Str at byte 15\n")}


class Server:
    """One compiler for all programs, so the library is read once. A dead one is replaced."""

    def __init__(self, gpu):
        self.gpu, self.process = gpu, None

    def build(self, source, binary):
        if not self.process:
            self.process = sp.Popen([self.gpu, "--std", STD, "--server"], text=True, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.STDOUT)
        p = self.process
        late = threading.Timer(60, p.kill)
        late.start()
        said = ""
        try:
            p.stdin.write(f"{binary}\t{source}\n")
            p.stdin.flush()
            while not re.fullmatch(r"\d+", (line := p.stdout.readline()).strip()):
                if not line:
                    raise BrokenPipeError
                said += line
        except BrokenPipeError:
            p.kill()
            self.process = None
            return f"the compiler ended with {p.wait()}, or took a minute: {said}"
        finally:
            late.cancel()
        return "" if line.strip() == "0" else said or "refused without a message"

    def close(self):
        if self.process:
            self.process.stdin.close()
            self.process.wait()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gpu", type=Path, default=ROOT / "build" / "blood-gpu")
    ap.add_argument("--filter", default="")
    ap.add_argument("--blood-only", action="store_true")
    ap.add_argument("--recorded", action="store_true")
    ap.add_argument("--record", action="store_true")
    args = ap.parse_args()
    names = [n for n in PROGRAMS if args.filter in n]
    want, bad = expected(), set()
    (ROOT / "build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        folders = {n: Path(tmp) / n for n in names}
        for n, f in folders.items():
            f.mkdir()
            (f / "main.blood").write_text(PROGRAMS[n])
        if not args.recorded:
            jobs = [(folders[n], mode) for n in names for mode in ("dev", "release")]
            with ThreadPoolExecutor(6) as pool:
                answers = dict(zip(jobs, pool.map(oracle, jobs)))
            if args.record:
                want.update({n: answers[folders[n], "dev"][1].decode() for n in names if answers[folders[n], "dev"][0] == 42})
                EXPECTED.write_text("".join(f"## {n}\n{want[n]}" for n in PROGRAMS if n in want))
            for (folder, mode), got in answers.items():
                if got != (42, want.get(folder.name, "nothing recorded").encode(), b""):
                    bad.add(folder.name)
                    print("FAIL", folder.name, f"Blood --{mode}:", short(got))
        print(f"Blood: {len(names) - len(bad)}/{len(names)} as recorded" if not args.recorded else "Blood: not asked")
        if args.blood_only:
            raise SystemExit(bool(bad) or not names)
        server = Server(args.gpu.resolve())
        passed = 0
        for n in names:
            if n in bad or n not in want:
                print("FAIL", n, "no answer of Blood to compare with")
                continue
            refused = server.build(folders[n] / "main.blood", folders[n] / "gpu")
            got = ("REFUSED", refused, b"") if refused else observe(folders[n] / "gpu")
            if n in NEWER:
                old, new = NEWER[n]
                assert want[n].endswith(old), "the reference compiler changed: " + n
                want[n] = want[n][: -len(old)] + new
            good = got == (42, want[n].encode(), b"")
            passed += good
            print("PASS" if good else "FAIL", n, "" if good else f"GPU: {short(got)}\n     Blood: {want[n][:400]!r}")
        server.close()
    print(f"\nderiver_json: {passed}/{len(names)} passed")
    raise SystemExit(passed < len(names) or not names)


if __name__ == "__main__":
    main()
