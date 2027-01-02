#pragma once
constexpr int MaxCWords=16; // SysV integer/pointer arguments after slice expansion, excluding the address
// Blood stdlib/runtime x86-64 codegen opcode IDs (RtOp = 740).
constexpr unsigned long long SyscallAsks=1ull<<40;
enum {
 RtOp = 740,
 RtStrEq = 0,         // (a: str, b: str) -> bool
 RtStrNe = 1,         // (a: str, b: str) -> bool
 RtStrByte = 2,       // (s: str, idx: u64) -> u8 (BoundsTrap if idx >= len)
 RtStrSlice = 3,      // (s: str, lo: u64, hi: u64) -> str (BoundsTrap if lo > hi || hi > len)
 RtStrStartsWith = 4, // (s: str, prefix: str) -> bool
 RtStrEndsWith = 5,   // (s: str, suffix: str) -> bool
 RtStrFromCstr = 6,   // (cstr: ptr) -> str (0 if cstr==0, else heap [len, bytes...])
 RtStrToCstr = 7,     // (s: str) -> ptr (heap NUL-terminated copy)
 RtWriteErr = 8,      // (s: str) -> u64(0) (write(2, s.bytes, s.len))
 RtReadAllFd = 9,     // (fd: i64) -> str (rdx=0 on ok, -errno on fail)
 RtFsReadText = 10,   // (path: str) -> str (rdx=0 on ok, -errno on fail)
 RtFsWrite = 11,      // (path: str, data: str) -> u64(0) (rdx=0 on ok, -errno on fail)
 RtFsExists = 12,     // (path: str) -> bool (faccessat F_OK == 0)
 RtClockMonoNs = 13,  // () -> u64 (CLOCK_MONOTONIC nanoseconds)
 RtEnvArg = 14,       // (idx: u64) -> str_or_0 (Blood arg idx -> argv[idx+1] as str, or 0)
 RtEnvVar = 15,       // (name: str) -> str_or_0 (getenv(name) as str, or 0)
 RtIoError = 17,      // (-errno or 0, path or 0 = <stdout> or 1 = <stderr>) -> error record of the
                      // std.sys.IoError declared at item `val`, or 0
 RtUtf8 = 18,         // (text, error record or 0) -> text and the record, or without one the record
                      // of a std.Malformed declared at item `val` when text is not UTF-8
 RtSyscall = 19,      // (arguments) -> rax. val = number | count<<32, and number -1: it is the first argument
                      // | SyscallAsks when the copies for it are given back after it, see keptCall()
 RtBytesBack = 20,    // (slice of u8, bytes) -> 0. Copies packed bytes into the words of the slice
 RtPath = 21,         // (str) -> NUL-terminated copy (BoundsTrap when the text holds a NUL). val 1: -> whether it holds none
 RtCopyC = 22,        // (record, C memory) -> 0. Copies fields between the words of a record and the bytes
                      // of a C struct. val = CopyC::bits
 RtAuxValue = 25,     // (kind: u64) -> u64 from the Linux startup vector, or zero
 RtStrWords = 24,     // (s: str) -> [u8] with a copy of its bytes, a word each
 RtStrCmp = 16,       // (a: str, b: str) -> 0 (less), 1 (equal), 2 (greater); unsigned bytes
 RtCallC = 26,        // (address, arguments) -> rax. Calls a C function with val words, up to MaxCWords
                      // With bit 24 it is C code of the package, and floats are marked too, see callC()
 RtStrFromChar = 23,  // (c: u32) -> str (1..4 UTF-8 bytes; surrogate/>0x10FFFF -> U+FFFD)
 RtProcess = 30,      // (arguments) -> 0, a value or -errno. val: which of processCalls
 RtCBack = 31,        // a function that C calls. val: 0 to 5 pushes that argument, 6 enters, 7 leaves with the value on top,
                      // 8 sets heap aside for these functions
                      // 9 enters with val>>8 locals from C that Blood called, and 10 leaves it, with the value in rax and xmm0.
                      // 16 to 23 push an f64 argument, 24 to 31 an f32
 RtLocaltime = 27,    // (t_ptr, tm_ptr) -> tm_ptr or 0 (Linux TZif/POSIX localtime_r)
 RtAffinity = 28,     // (pid, bytes, mask) -> 0 or -errno. sched_getaffinity, which clears the rest of the mask
 RtOnlineCpus = 29,   // (name) -> sysconf(name) for _SC_NPROCESSORS_ONLN, else or on failure -1
};

// count words from word `word` of a record on, each 1<<log bytes from byte `at` of the C struct on. With
// `rows`, the record is an array of that many records, `stride` bytes apart in C.
struct CopyC{
 int log,word,count,at,rows,stride;bool sign,back; // back: from C to the record
 __host__ __device__ bool fits()const{return word<256&&count<65536&&at<65536&&rows<512&&stride<2048;}
 __host__ __device__ U bits()const{return U(log)|U(sign)<<2|U(back)<<3|U(word)<<4|U(count)<<12|U(at)<<28|U(rows)<<44|U(stride)<<53;}
 static __host__ __device__ CopyC of(U v){
  return {int(v&3),int(v>>4&255),int(v>>12&65535),int(v>>28&65535),int(v>>44&511),int(v>>53),bool(v>>2&1),bool(v>>3&1)};}
};
