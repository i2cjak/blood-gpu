"""Require a new lifetime and layout review when an audited std body changes."""
import hashlib
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify as V
import windows_addresses

AUDIT = """
rt/scratch ScratchU32.new a17555edf47e89642ec353a047b84d6777557398db1ba49259bdbd5d85ed7aae
rt/scratch ScratchU32.wipe 3dcdaccefd48fae1bc826dc4c9287aebedc4ad9268b35ed42f0f4b00a0222d46
rt/scratch ScratchU64.new bd28db3bde9e406360d32fdfad1f781c36234a288fb24e076924b033a36c25c3
rt/scratch ScratchU64.wipe eb7f2c31aabe82101acbc8847c0b941508fbb49860d9315076a03a23103c3e9d
rt/libc raw_read_into dac88655fc5e5da3dad8bc5d64439ef511c24c0b91950a0037223f539b573abb
rt/sync cgroup_read_all_with_cap ef4a1d70a8b0d3c54f88949734d450320fc13eb3e4f391ad918de8be858c4a0b
rt/mem rt_slice_ptr 0145f1e66722ae026c35eed5b7d99890b774cdb39b7ddf81b57cb2439b0337d6
rt/mem rt_memmove e4e560c87d803907688aa965fd860c808044f5e22ed2701395824b3e57cca315
rt/mem rt_memcpy df103d02444ce09e47cee130aa15c6addc20f04384138c6d61deae9f6863dbbf
rt/mem std.rt.slice_eq_u8 4e65338a2a7016debc969ad3fe14ef057f14f5d1bf7f35babea49ade3b2cf400
rt/cstr ffi_cstr_arena_bytes 05b1ac2f28d9ab3a6267214b38481e902685f8928626f904e756ecad060f3c1f
rt/cstr ffi_cstr_arena_raw dc8a24c4da29e4145b9b4af6503dda51769b16a764b54adba3b539159a42704f
rt/arena arena_alloc 64527de810254f4a87cdcaf97726b8fe588c981ae106eb4ef42476abdb9a620f
rt/cstr ffi_cstr_inline_raw 63d78cb7456dae24f0a1508d336a161826a0f4f528c5adf316afdab356878c22
rt/args rt_win_wtf8_token_str 2f565067c02fca37fbce12a31376377ca2c41fa4e51864d0086f02c02b327fbb
rt/term_exit/host std.os.term_write_once 522e66dfa90ffe6a1966bd01c340ef9922f34f4c412daeb55cfc311f7a084b50
rt/term_exit/host std.os.term_read_once bb7260c2d92f26a36f663baa540a45570b603197282b6755910c129714c0ec9f
rt/term_exit/api std.rt.term_exit_register 4c36e8f5f5aa0887ce65f80acd85e9381d0ff9fec986631830cc742eb3011261
rt/term_exit/api std.rt.term_exit_step bca2cdbcdb49f58a68298d45008900c7a4d1764d88f24d971da133111214a6c8
rt/term_exit/api std.os.term_exit_step_for 6720d65a960850b4f25e8916dbd9be9e85dc1e007bc1029ef3fdae3be5d1ac31
rt/term_exit/api std.os.term_exit_set_prop_for 10ab16e8ebbbd8a9dac6fe08b7bba6ceab849fda7ba09de49d5d5948f96ddea1
rt/term_exit/api term_exit_write_owned_once 07be8ad568c7185c5b5eb4717d0a15a939e042b4119eaee948bc88051d75c62c
rt/term_exit/api term_exit_write_bounded 8f8d53f54f59918530fda30fff462dcd6180f465712e230709671196b394e75e
rt/term_exit/api te_register_cleanup f14db5eff0350170f1fc893d45fbecd6ce56244366761530470ffc9b5e787535
rt/term_exit/api te_cleanup_step_for 1495d60fe727f24af211a34b11422f8c9cfb7e7fa2b6fe16a6160c1d90b29fd6
rt/term_exit/api te_protected_io 9061a0c1bef1be7745f44f6b54ce9fedbc384bf6a335d60b53bd1662115947f3
rt/term_exit/win_exit std.os.term_win_exit_write_bounded 6a5d65d5adab5d23b0deb6d461cec1da440df6dedae178d74e945ebe6a807aa7
rt/term_exit/win_exit term_win_exit_set_undo e153eee9cb18720b1537fd3d343a0cd22a34317a2e9ebf7d7481f27419d32f0e
rt/term_exit/win_exit twx_fill_wreq_buf 0d69bae84077b38651b09e17ae41e64b1d4402bc1033d8bc13a42554858ee2e8
rt/term_exit/win_exit twx_set_undo_publish 9118e0baa3c733a10411915e71bcc3d9271e51071f78622bf6be9e93a767ada6
sys/win_process winp_slice_u8_ptr 72dfa0bb2675372aecd4b1ff3fa737f91114c3e82a55685ea51402b7827cf92b
sys/win_process winp_rt_memcpy 6074d0536e2259ee48b880b0aeee9b76cb05b9d15efbeec347bc8cde587ee90f
sys/win_process/run winp_append_pinned d663145c5ee2d757a64919dff12c057bb175c94875b477a57f729112885d757b
sys/win_process/read_pipe winp_append_pinned_bytes 54a133be8b1a93f9f1dc64e74b7cb0dec9cc1ffc90828cb2a0e525c16800e646
sys/win_process/pipes win_pipe_write_all 63313e27ea059070edb64384d7b945015832551a79798622a7777508d66cf076
os/net net_slice_ptr bc9d7034cb0fe8419af276de0c99e2906c167c67631dfc427103acfb749054ee
os/net std.send_vectored2_flags 91e0bebad9f0b5ba7b928c788dc7033dd75b51e7ac1cdefbd922af673a173a2b
os/ktls std.os.ktls_send_record 394cf617aa744f11a904f600bd9cdbc58a9490b53043ce6f442406d930684bf0
os/ktls std.os.ktls_recv df4fcf8102fdc2c4d982fb3905042087ad9851c7e130401f57dea650d0ac1a32
os/ktls ktls_cmsg_addr 5228d8420db5dbf1ac14b165c27bc95e58de18131b0d8bc86a71e4c367988036
rt/term_exit/api term_exit_read_owned_once 63c808891bf6d94bc2185d124c23c912f916a7afeef71beb028f3216b0d1de1e
rt/term_exit/abi te_opt_ptr 6cb277574bed55cd394f6aebe33117f5032b5053ad547f0d1e1dddb877e8d228
sys/uring uring_slice_ptr 846f2e4255c8095ea76eaa8449250e5ef86ee0cc1ede66c189b8453b7be89f32
sys/uring UringSendTable.insert bb429f9a0f1cef585b06f7452889de52cf069e3686c8df4bfd434b0f154f355b
sys/uring UringSendTable.complete 5b6be7bb987c89a40cf76f0ddc605901b1a7ded170e46a11861389bc074e2fc4
sys/pal/win/host win_u8_slice_ptr 44c600519a37b01934d3a0b14230637840b2ebbfa054de75a4edbc486e90c5be
sys/pal/win/host/console_read win_read_stdin_file c36bdb9c20983a2ab88444ce49911f30c5c661a40a2c6f543c6d9f17e52ebaa4
sys/pal/win/host/console_write win_write_file_all 7bb60f6228df893ddd26b22142a0b62d8e3fa317a1cd117a2a9edef1429afa1b
sys/pal/win/host win_random_into 8c7db8961ecd6d21781123f86fd2a8b140b5efe0ef81278f0aa5e1c0363a2a11
sys/pal/win/host win_random_u64 855147e56f81c91c581dc0f7519f120ece2189c5f864ef5bf852e386c56de5dd
sys/fs/physical_path physical_path_slice_ptr 8ec2fcbf102aa436170601547ad87fdca2bc37ead2aeeb349ea4e2ecc4f7d7ca
sys/fs/physical_path std.sys.darwin_fd_path 60f557f95ebd5788e95ae2020c4581bedb763933f7aff540fe44bfeea827d829
mem/mmap_table mmtbl_pub_slice b6e9d5877359ccaf98e784f8ae73c9f8f14015074bc85805f25d2f75adf0e8c8
mem/mmap_table std.ReadMap.view_of 1be1177945bffbfd5c91cdd07645955ec71a7f25097076335cb87edb90daec53
rt/buf cell_alloc_aligned 2f3bb34440b67e3e4445fc717668a82a398fca4601d763b8ec225b4a054e2a2a
"""


def digest(lib, file, name):
    text = (lib / (file + '.blood')).read_text()
    # Top-level closing braces start a line. Intrinsic declarations end in ';'.
    hits = list(re.finditer(r'^(?:@overflow\(trap\) )?(?:pub |priv )?fn ' +
                            re.escape(name) + r'\(', text, re.M))
    assert len(hits) == 1, (file, name, len(hits))
    start = hits[0].start()
    line = text[start:text.index('\n', start)]
    end = start + len(line) if line.endswith(';') else text.index('\n}', start) + 2
    return hashlib.sha256(text[start:end].encode()).hexdigest()


def check(lib):
    for row in AUDIT.splitlines():
        if row:
            file, name, expected = row.split()
            assert digest(lib, file, name) == expected, f'Review raw slice use in {file}.blood {name}'
    windows_addresses.check(lib)


if __name__ == '__main__':
    check(V.library())
