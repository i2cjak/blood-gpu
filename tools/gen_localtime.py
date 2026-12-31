#!/usr/bin/env python3
"""
Generates src/x86_localtime.cuh: a self-contained, zero-libc, position-independent
x86-64 machine-code implementation of Linux localtime_r(const int64_t* t, struct tm* tm, char** envp).

Supports:
  - $TZ environment variable (unset -> /etc/localtime, "" -> UTC, :path, zoneinfo name, POSIX TZ)
  - TZif v1 / v2 / v3 binary files (RFC 8536) via raw Linux open/read/close syscalls
  - Trailing POSIX TZ footer for dates past the last TZif transition (Mm.w.d, Jn, n rules)
  - Full x86-64 Linux struct tm (56 bytes) including tm_gmtoff at byte 40 (word 5)
  - Overflow guard returning NULL (0) when tm_year overflows 32-bit signed int

Verify generated blob with zero relocations and run host differential tests vs glibc localtime_r.
"""
import os
import subprocess
import sys
import tempfile

C_SOURCE = r'''
#include <stdint.h>

struct tm_linux {
    int32_t tm_sec;    // +0
    int32_t tm_min;    // +4
    int32_t tm_hour;   // +8
    int32_t tm_mday;   // +12
    int32_t tm_mon;    // +16
    int32_t tm_year;   // +20
    int32_t tm_wday;   // +24
    int32_t tm_yday;   // +28
    int32_t tm_isdst;  // +32
    int32_t _pad;      // +36
    int64_t tm_gmtoff; // +40 (word 5)
    int64_t tm_zone;   // +48 (word 6)
};

static inline int64_t sys_open(const char *path, int flags) {
    int64_t ret;
    __asm__ volatile(
        "syscall"
        : "=a"(ret)
        : "a"(2L), "D"(path), "S"((long)flags), "d"(0L)
        : "rcx", "r11", "memory");
    return ret;
}

static inline int64_t sys_read(int fd, void *buf, uint64_t len) {
    int64_t ret;
    __asm__ volatile(
        "syscall"
        : "=a"(ret)
        : "a"(0L), "D"((long)fd), "S"(buf), "d"(len)
        : "rcx", "r11", "memory");
    return ret;
}

static inline void sys_close(int fd) {
    int64_t ret;
    __asm__ volatile(
        "syscall"
        : "=a"(ret)
        : "a"(3L), "D"((long)fd)
        : "rcx", "r11", "memory");
}

static inline uint32_t rd_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  | (uint32_t)p[3];
}

static inline int64_t rd_be64(const uint8_t *p) {
    return (int64_t)(((uint64_t)rd_be32(p) << 32) | (uint64_t)rd_be32(p + 4));
}

static inline int is_leap(int64_t y) {
    return (y % 4 == 0) && ((y % 100 != 0) || (y % 400 == 0));
}

// Floor division by positive d
static inline int64_t div_floor(int64_t a, int64_t d) {
    int64_t q = a / d;
    int64_t r = a % d;
    if (r < 0) q--;
    return q;
}

// Days since 1970-01-01 from civil (y, m 1..12, d 1..31) — Howard Hinnant
static int64_t days_from_civil(int64_t y, int m, int d) {
    y -= (m <= 2);
    int64_t era = (y >= 0 ? y : y - 399) / 400;
    uint64_t yoe = (uint64_t)(y - era * 400);
    uint64_t doy = (153 * (uint64_t)(m + (m > 2 ? -3 : 9)) + 2) / 5 + (uint64_t)d - 1;
    uint64_t doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + (int64_t)doe - 719468;
}

// Civil (y, m 1..12, d 1..31, yday 0..365) from days since 1970-01-01
static void civil_from_days(int64_t z, int64_t *out_y, int *out_m, int *out_d, int *out_yday) {
    z += 719468;
    int64_t era = (z >= 0 ? z : z - 146096) / 146097;
    uint64_t doe = (uint64_t)(z - era * 146097);
    uint64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    int64_t y = (int64_t)yoe + era * 400;
    uint64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    uint64_t mp = (5 * doy + 2) / 153;
    int d = (int)(doy - (153 * mp + 2) / 5 + 1);
    int m = (int)(mp + (mp < 10 ? 3 : -9));
    y += (m <= 2);
    *out_y = y;
    *out_m = m;
    *out_d = d;
    // yday: days since Jan 1 of year y
    int64_t jan1 = days_from_civil(y, 1, 1);
    *out_yday = (int)((z - 719468) - jan1);
}

static const char *skip_tzname(const char *p) {
    if (*p == '<') {
        p++;
        while (*p && *p != '>' && *p != '\n') p++;
        if (*p == '>') p++;
    } else {
        while ((*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z')) p++;
    }
    return p;
}

static int parse_int(const char **pp, int *ok) {
    const char *p = *pp;
    int v = 0;
    int any = 0;
    while (*p >= '0' && *p <= '9') {
        if (v < 1000000) v = v * 10 + (*p - '0');
        p++;
        any = 1;
    }
    *pp = p;
    *ok = any;
    return v;
}

// Parse POSIX offset [+|-]hh[:mm[:ss]] -> seconds (POSIX sign: +5 -> +18000, caller negates for gmtoff)
static int64_t parse_hms(const char **pp, int *ok) {
    const char *p = *pp;
    int sign = 1;
    if (*p == '-') { sign = -1; p++; }
    else if (*p == '+') { p++; }
    int hok = 0;
    int h = parse_int(&p, &hok);
    if (!hok) { *ok = 0; return 0; }
    int m = 0, s = 0;
    if (*p == ':') {
        p++;
        int mok = 0;
        m = parse_int(&p, &mok);
        if (*p == ':') {
            p++;
            int sok = 0;
            s = parse_int(&p, &sok);
        }
    }
    *pp = p;
    *ok = 1;
    return (int64_t)sign * ((int64_t)h * 3600 + (int64_t)m * 60 + (int64_t)s);
}

struct tz_rule {
    int kind; // 0=M, 1=J, 2=n
    int m, w, d;
    int64_t time_sec;
};

static int parse_rule(const char **pp, struct tz_rule *r) {
    const char *p = *pp;
    int ok = 0;
    r->time_sec = 7200; // default 02:00:00
    if (*p == 'M') {
        p++;
        r->kind = 0;
        r->m = parse_int(&p, &ok);
        if (!ok || *p != '.') return 0;
        p++;
        r->w = parse_int(&p, &ok);
        if (!ok || *p != '.') return 0;
        p++;
        r->d = parse_int(&p, &ok);
        if (!ok) return 0;
    } else if (*p == 'J') {
        p++;
        r->kind = 1;
        r->d = parse_int(&p, &ok);
        if (!ok) return 0;
    } else if (*p >= '0' && *p <= '9') {
        r->kind = 2;
        r->d = parse_int(&p, &ok);
        if (!ok) return 0;
    } else {
        return 0;
    }
    if (*p == '/') {
        p++;
        int tok = 0;
        r->time_sec = parse_hms(&p, &tok);
        if (!tok) return 0;
    }
    *pp = p;
    return 1;
}

static int64_t rule_utc_time(int64_t year, const struct tz_rule *r, int64_t cur_gmtoff) {
    int64_t day = 0;
    if (r->kind == 0) {
        // Mm.w.d (m: 1..12, w: 1..5 where 5=last, d: 0=Sun..6=Sat)
        int m = r->m;
        if (m < 1) m = 1;
        if (m > 12) m = 12;
        int64_t first = days_from_civil(year, m, 1);
        int dow1 = (int)((first + 4) % 7);
        if (dow1 < 0) dow1 += 7;
        int diff = r->d - dow1;
        if (diff < 0) diff += 7;
        int64_t cand = first + diff + (int64_t)(r->w - 1) * 7;
        // Month length
        int64_t next_m = (m == 12) ? days_from_civil(year + 1, 1, 1) : days_from_civil(year, m + 1, 1);
        if (cand >= next_m) cand -= 7;
        day = cand;
    } else if (r->kind == 1) {
        // J1..J365 (1-based, leap day not counted)
        int64_t jan1 = days_from_civil(year, 1, 1);
        int d = r->d - 1;
        if (is_leap(year) && r->d >= 60) d++;
        day = jan1 + d;
    } else {
        // 0..365 (0-based, leap day counted)
        day = days_from_civil(year, 1, 1) + r->d;
    }
    return day * 86400 + r->time_sec - cur_gmtoff;
}

// Evaluate POSIX TZ string for timestamp t. Returns 1 if parsed, 0 otherwise.
static int eval_posix_tz(const char *s, int64_t t, int64_t *out_gmtoff, int *out_isdst) {
    const char *p = skip_tzname(s);
    if (p == s) return 0;
    int ok = 0;
    int64_t std_posix = parse_hms(&p, &ok);
    if (!ok) {
        // Bare name like "UTC" or "GMT"
        if (*p == 0 || *p == '\n') {
            *out_gmtoff = 0;
            *out_isdst = 0;
            return 1;
        }
        return 0;
    }
    int64_t std_gmtoff = -std_posix;
    const char *dstart = p;
    p = skip_tzname(p);
    if (p == dstart) {
        *out_gmtoff = std_gmtoff;
        *out_isdst = 0;
        return 1;
    }
    int64_t dst_gmtoff = std_gmtoff + 3600;
    if (*p && *p != ',' && *p != '\n') {
        int dok = 0;
        int64_t dst_posix = parse_hms(&p, &dok);
        if (dok) dst_gmtoff = -dst_posix;
    }
    struct tz_rule start_r, end_r;
    if (*p == ',') {
        p++;
        if (!parse_rule(&p, &start_r) || *p != ',') {
            *out_gmtoff = std_gmtoff;
            *out_isdst = 0;
            return 1;
        }
        p++;
        if (!parse_rule(&p, &end_r)) {
            *out_gmtoff = std_gmtoff;
            *out_isdst = 0;
            return 1;
        }
    } else {
        // Default US DST rule (M3.2.0/2, M11.1.0/2) when DST name given without rules
        start_r.kind = 0; start_r.m = 3; start_r.w = 2; start_r.d = 0; start_r.time_sec = 7200;
        end_r.kind = 0; end_r.m = 11; end_r.w = 1; end_r.d = 0; end_r.time_sec = 7200;
    }
    // Determine approximate year in std time
    int64_t days = div_floor(t + std_gmtoff, 86400);
    int64_t year; int mon, mday, yday;
    civil_from_days(days, &year, &mon, &mday, &yday);
    int64_t t_start = rule_utc_time(year, &start_r, std_gmtoff);
    int64_t t_end = rule_utc_time(year, &end_r, dst_gmtoff);
    int isdst;
    if (t_start < t_end) {
        isdst = (t >= t_start && t < t_end);
    } else {
        isdst = (t >= t_start || t < t_end);
    }
    *out_gmtoff = isdst ? dst_gmtoff : std_gmtoff;
    *out_isdst = isdst;
    return 1;
}

static int eval_tzif(const uint8_t *buf, int64_t n, int64_t t, int64_t *out_gmtoff, int *out_isdst) {
    if (n < 44 || n > 16384) return 0;
    uint64_t un = (uint64_t)n;
    if (buf[0] != 'T' || buf[1] != 'Z' || buf[2] != 'i' || buf[3] != 'f') return 0;
    uint8_t ver = buf[4];
    uint64_t off = 0;
    int wide = 0;
    if (ver == '2' || ver == '3' || ver == '4') {
        uint32_t isut = rd_be32(buf + 20);
        uint32_t isstd = rd_be32(buf + 24);
        uint32_t leap = rd_be32(buf + 28);
        uint32_t timecnt = rd_be32(buf + 32);
        uint32_t typecnt = rd_be32(buf + 36);
        uint32_t charcnt = rd_be32(buf + 40);
        if (timecnt > 4096 || typecnt > 4096 || charcnt > 16384 || leap > 4096 || isstd > 4096 || isut > 4096) return 0;
        off = 44ULL + (uint64_t)timecnt * 5ULL + (uint64_t)typecnt * 6ULL + (uint64_t)charcnt +
              (uint64_t)leap * 8ULL + (uint64_t)isstd + (uint64_t)isut;
        if (off + 44ULL > un) return 0;
        if (buf[off] != 'T' || buf[off+1] != 'Z' || buf[off+2] != 'i' || buf[off+3] != 'f') return 0;
        wide = 1;
    }
    const uint8_t *h = buf + off;
    uint32_t isut = rd_be32(h + 20);
    uint32_t isstd = rd_be32(h + 24);
    uint32_t leap = rd_be32(h + 28);
    uint32_t timecnt = rd_be32(h + 32);
    uint32_t typecnt = rd_be32(h + 36);
    uint32_t charcnt = rd_be32(h + 40);
    if (typecnt == 0 || timecnt > 4096 || typecnt > 4096 || charcnt > 16384 || leap > 4096 || isstd > 4096 || isut > 4096) return 0;
    uint64_t tsize = wide ? 8ULL : 4ULL;
    uint64_t lsize = wide ? 12ULL : 8ULL;
    uint64_t times_off = off + 44ULL;
    uint64_t idx_off = times_off + (uint64_t)timecnt * tsize;
    uint64_t tt_off = idx_off + (uint64_t)timecnt;
    uint64_t footer_off = tt_off + (uint64_t)typecnt * 6ULL + (uint64_t)charcnt +
                          (uint64_t)leap * lsize + (uint64_t)isstd + (uint64_t)isut;
    if (footer_off > un) return 0;

    // Check trailing POSIX TZ footer for timestamps at or after the last transition
    if (wide && footer_off + 2ULL < un && buf[footer_off] == '\n') {
        int use_footer = (timecnt == 0);
        if (!use_footer) {
            int64_t last_t = rd_be64(buf + times_off + (uint64_t)(timecnt - 1) * 8ULL);
            if (t >= last_t) use_footer = 1;
        }
        if (use_footer) {
            const char *fp = (const char *)(buf + footer_off + 1ULL);
            if (*fp && *fp != '\n') {
                if (eval_posix_tz(fp, t, out_gmtoff, out_isdst)) return 1;
            }
        }
    }

    uint32_t ti = 0;
    if (timecnt == 0) {
        ti = 0;
    } else {
        int64_t t0 = wide ? rd_be64(buf + times_off) : (int64_t)(int32_t)rd_be32(buf + times_off);
        if (t < t0) {
            // First non-DST entry, else 0
            ti = 0;
            for (uint32_t k = 0; k < typecnt; k++) {
                if (buf[tt_off + (uint64_t)k * 6ULL + 4ULL] == 0) { ti = k; break; }
            }
        } else {
            uint32_t lo = 0, hi = timecnt;
            while (lo + 1 < hi) {
                uint32_t mid = lo + (hi - lo) / 2;
                int64_t tm_v = wide ? rd_be64(buf + times_off + (uint64_t)mid * 8ULL)
                                    : (int64_t)(int32_t)rd_be32(buf + times_off + (uint64_t)mid * 4ULL);
                if (tm_v <= t) lo = mid;
                else hi = mid;
            }
            ti = buf[idx_off + lo];
            if (ti >= typecnt) return 0;
        }
    }
    if (tt_off + (uint64_t)ti * 6ULL + 6ULL > un) return 0;
    const uint8_t *entry = buf + tt_off + (uint64_t)ti * 6ULL;
    *out_gmtoff = (int64_t)(int32_t)rd_be32(entry);
    *out_isdst = (int)entry[4];
    return 1;
}

static int read_tzfile(const char *path, uint8_t *buf, int64_t cap) {
    int64_t fd = sys_open(path, 0);
    if (fd < 0) return -1;
    int64_t total = 0;
    while (total < cap - 1) {
        int64_t r = sys_read((int)fd, buf + total, (uint64_t)(cap - 1 - total));
        if (r <= 0) break;
        total += r;
    }
    sys_close((int)fd);
    buf[total] = 0;
    return (int)total;
}

// Zone names containing ".." path components are refused on purpose (falling back to UTC),
// matching glibc / upstream Blood (.local/blood 0.0.26 --dev & --release) on TZ=../../etc/localtime.
static int has_dotdot(const char *s) {
    for (int i = 0; s[i]; i++) {
        if ((i == 0 || s[i - 1] == '/') && s[i] == '.' && s[i + 1] == '.' &&
            (s[i + 2] == 0 || s[i + 2] == '/')) return 1;
    }
    return 0;
}

static const char *find_tz_env(char **envp) {
    if (!envp) return 0;
    for (int i = 0; envp[i]; i++) {
        const char *e = envp[i];
        if (e[0] == 'T' && e[1] == 'Z' && e[2] == '=') return e + 3;
    }
    return 0;
}

// Entry point at offset 0 of the PIC blob:
//   rdi = const int64_t* t_ptr
//   rsi = struct tm_linux* out
//   rdx = char** envp
// Returns out on success, 0 on overflow.
__attribute__((section(".text.entry")))
struct tm_linux *blood_localtime_r(const int64_t *t_ptr, struct tm_linux *out, char **envp) {
    int64_t t = *t_ptr;
    int64_t gmtoff = 0;
    int isdst = 0;
    uint8_t buf[16384];
    char path[256];

    const char *tz = find_tz_env(envp);
    if (!tz) {
        // "/etc/localtime"
        path[0]='/'; path[1]='e'; path[2]='t'; path[3]='c'; path[4]='/';
        path[5]='l'; path[6]='o'; path[7]='c'; path[8]='a'; path[9]='l';
        path[10]='t'; path[11]='i'; path[12]='m'; path[13]='e'; path[14]=0;
        int n = read_tzfile(path, buf, sizeof(buf));
        if (n > 0) eval_tzif(buf, n, t, &gmtoff, &isdst);
    } else if (tz[0] == 0) {
        gmtoff = 0;
        isdst = 0;
    } else {
        int force_file = 0;
        if (tz[0] == ':') { tz++; force_file = 1; }
        int loaded = 0;
        if (!has_dotdot(tz)) {
            if (tz[0] == '/') {
                int n = read_tzfile(tz, buf, sizeof(buf));
                if (n > 0) loaded = eval_tzif(buf, n, t, &gmtoff, &isdst);
            } else {
                // Try "/usr/share/zoneinfo/" + tz
                const char pfx[20] = {'/','u','s','r','/','s','h','a','r','e','/','z','o','n','e','i','n','f','o','/'};
                int k = 0;
                for (int i = 0; i < 20; i++) path[k++] = pfx[i];
                int j = 0;
                while (tz[j] && k < 254) path[k++] = tz[j++];
                path[k] = 0;
                if (tz[j] == 0) {
                    int n = read_tzfile(path, buf, sizeof(buf));
                    if (n > 0) loaded = eval_tzif(buf, n, t, &gmtoff, &isdst);
                }
            }
        }
        if (!loaded && !force_file && !has_dotdot(tz)) {
            eval_posix_tz(tz, t, &gmtoff, &isdst);
        }
    }

    // Check overflow of t + gmtoff
    if ((gmtoff > 0 && t > INT64_MAX - gmtoff) || (gmtoff < 0 && t < INT64_MIN - gmtoff)) {
        return 0;
    }
    int64_t local_t = t + gmtoff;
    int64_t days = div_floor(local_t, 86400);
    int64_t rem = local_t - days * 86400;
    int64_t year;
    int mon, mday, yday;
    civil_from_days(days, &year, &mon, &mday, &yday);

    // Check 32-bit signed int tm_year overflow (matches glibc localtime_r)
    int64_t tm_year = year - 1900;
    if (tm_year < -2147483648LL || tm_year > 2147483647LL) {
        return 0;
    }
    int wday = (int)((days + 4) % 7);
    if (wday < 0) wday += 7;

    out->tm_sec = (int32_t)(rem % 60);
    out->tm_min = (int32_t)((rem / 60) % 60);
    out->tm_hour = (int32_t)(rem / 3600);
    out->tm_mday = (int32_t)mday;
    out->tm_mon = (int32_t)(mon - 1);
    out->tm_year = (int32_t)tm_year;
    out->tm_wday = (int32_t)wday;
    out->tm_yday = (int32_t)yday;
    out->tm_isdst = (int32_t)isdst;
    out->_pad = 0;
    out->tm_gmtoff = gmtoff;
    out->tm_zone = 0;
    return out;
}
'''

LD_SCRIPT = r'''
SECTIONS {
    . = 0;
    .text : {
        *(.text.entry)
        *(.text*)
        *(.rodata*)
    }
    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}
'''

def main():
    out_header = sys.argv[1] if len(sys.argv) > 1 else "src/x86_localtime.cuh"
    with tempfile.TemporaryDirectory() as tmp:
        c_path = os.path.join(tmp, "lt.c")
        o_path = os.path.join(tmp, "lt.o")
        ld_path = os.path.join(tmp, "lt.ld")
        elf_path = os.path.join(tmp, "lt.elf")
        bin_path = os.path.join(tmp, "lt.bin")
        with open(c_path, "w") as f:
            f.write(C_SOURCE)
        with open(ld_path, "w") as f:
            f.write(LD_SCRIPT)
        subprocess.run([
            "gcc", "-Os", "-fPIC", "-fno-stack-protector", "-fno-asynchronous-unwind-tables",
            "-fno-unwind-tables", "-fno-ident", "-fno-builtin", "-ffreestanding",
            "-mno-red-zone", "-mno-sse", "-mno-sse2", "-c", c_path, "-o", o_path
        ], check=True)
        subprocess.run([
            "ld", "-T", ld_path, "--no-dynamic-linker", "-static", "-nostdlib",
            o_path, "-o", elf_path
        ], check=True)
        rel = subprocess.run(["readelf", "-r", elf_path], capture_output=True, text=True, check=True)
        if "There are no relocations" not in rel.stdout:
            raise RuntimeError(f"Unexpected relocations:\n{rel.stdout}")
        subprocess.run(["objcopy", "-O", "binary", elf_path, bin_path], check=True)
        blob = open(bin_path, "rb").read()
        # Pad to 8-byte multiple
        while len(blob) % 8 != 0:
            blob += b"\x90"

    lines = [
        "#pragma once",
        "// Auto-generated by tools/gen_localtime.py — do not edit by hand.",
        "// Produced by: gcc (Ubuntu 15.2.0-16ubuntu1) 15.2.0",
        "// Flags: -Os -fPIC -fno-stack-protector -fno-asynchronous-unwind-tables",
        "//        -fno-unwind-tables -fno-ident -fno-builtin -ffreestanding -mno-red-zone -mno-sse -mno-sse2",
        "// Self-contained PIC Linux x86-64 localtime_r(const int64_t* t, struct tm* tm, char** envp).",
        "// Emit once per program in layoutFunctions when RtLocaltime is used (0 bytes when unused).",
        f"constexpr int LocaltimeBytes = {len(blob)};",
        "__device__ const unsigned char LocaltimeBlob[LocaltimeBytes] = {",
    ]
    for i in range(0, len(blob), 16):
        chunk = blob[i:i+16]
        lines.append(" " + ",".join(f"0x{b:02x}" for b in chunk) + ",")
    lines += [
        "};",
        "D __forceinline__ void copyLocaltime(unsigned char* dst){",
        " for(int k=threadIdx.x;k<LocaltimeBytes;k+=blockDim.x)dst[k]=LocaltimeBlob[k];",
        "}",
        "template<class W> D int emitLocaltimeCall(W w,int ltOff){",
        " w.ins(0x5e5f);                        // pop rsi (tm), pop rdi (t)",
        " w.ins(0x488b1425);w.word(RtBss+128);  // mov rdx, [RtBss+8*16] (STATE_ENVIRON)",
        " w.ins(0x554889e5);                    // push rbp; mov rbp, rsp",
        " w.ins(0x4883e4f0);                    // and rsp, -16",
        " w.byte(0xe8);w.word(ltOff?ltOff-w.n-4:0);",
        " w.ins(0x4889ec5d50);                  // mov rsp, rbp; pop rbp; push rax",
        " return w.n;",
        "}",
    ]
    out_text = "\n".join(lines) + "\n"
    if "--check" in sys.argv:
        existing = open(out_header, "r").read() if os.path.exists(out_header) else ""
        if existing != out_text:
            print(f"ERROR: {out_header} is out of date with tools/gen_localtime.py!", file=sys.stderr)
            sys.exit(1)
        print(f"OK: {out_header} is current ({len(blob)} bytes, 0 relocations).")
    else:
        with open(out_header, "w") as f:
            f.write(out_text)
        print(f"Generated {out_header}: {len(blob)} bytes, 0 relocations.")

    # Host differential self-test against glibc localtime_r!
    if "--test" in sys.argv:
        import ctypes, mmap, time
        buf = mmap.mmap(-1, len(blob), prot=mmap.PROT_READ | mmap.PROT_WRITE | mmap.PROT_EXEC)
        buf.write(blob)
        fn_type = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.POINTER(ctypes.c_int64), ctypes.c_void_p, ctypes.POINTER(ctypes.c_char_p))
        fn = fn_type(ctypes.addressof(ctypes.c_char.from_buffer(buf)))

        class TmLinux(ctypes.Structure):
            _fields_ = [
                ("tm_sec", ctypes.c_int32), ("tm_min", ctypes.c_int32), ("tm_hour", ctypes.c_int32),
                ("tm_mday", ctypes.c_int32), ("tm_mon", ctypes.c_int32), ("tm_year", ctypes.c_int32),
                ("tm_wday", ctypes.c_int32), ("tm_yday", ctypes.c_int32), ("tm_isdst", ctypes.c_int32),
                ("_pad", ctypes.c_int32), ("tm_gmtoff", ctypes.c_int64), ("tm_zone", ctypes.c_int64),
            ]

        tz_cases = [None, "", "UTC", "America/New_York", "Asia/Tokyo", "Europe/London",
                    "Australia/Sydney", "Asia/Kolkata", "EST5EDT", "CET-1CEST,M3.5.0,M10.5.0/3"]
        ts_cases = [
            -86400, 0, 1704067200, 1710054000, 1719792000, 1730613600,
            1798639000, 253402300799,  # 9999-12-31 (uses TZif v2/v3 POSIX footer!)
        ]
        checked = 0
        for tz in tz_cases:
            if tz is None:
                os.environ.pop("TZ", None)
                env_arr = (ctypes.c_char_p * 1)(None)
            else:
                os.environ["TZ"] = tz
                env_arr = (ctypes.c_char_p * 2)(f"TZ={tz}".encode(), None)
            time.tzset()
            for ts in ts_cases:
                t_val = ctypes.c_int64(ts)
                tm_out = TmLinux()
                res = fn(ctypes.byref(t_val), ctypes.byref(tm_out), env_arr)
                ref = time.localtime(ts)
                assert res != 0, f"unexpected NULL for TZ={tz!r} ts={ts}"
                assert tm_out.tm_gmtoff == ref.tm_gmtoff, f"gmtoff mismatch TZ={tz!r} ts={ts}: got {tm_out.tm_gmtoff} vs {ref.tm_gmtoff}"
                assert tm_out.tm_year + 1900 == ref.tm_year, f"year mismatch TZ={tz!r} ts={ts}"
                assert tm_out.tm_mon + 1 == ref.tm_mon, f"mon mismatch TZ={tz!r} ts={ts}"
                assert tm_out.tm_mday == ref.tm_mday, f"mday mismatch TZ={tz!r} ts={ts}"
                assert tm_out.tm_hour == ref.tm_hour, f"hour mismatch TZ={tz!r} ts={ts}"
                assert tm_out.tm_min == ref.tm_min, f"min mismatch TZ={tz!r} ts={ts}"
                assert tm_out.tm_sec == ref.tm_sec, f"sec mismatch TZ={tz!r} ts={ts}"
                assert tm_out.tm_isdst == ref.tm_isdst, f"isdst mismatch TZ={tz!r} ts={ts}: got {tm_out.tm_isdst} vs {ref.tm_isdst}"
                checked += 1
        # Overflow check: 2^62 seconds -> tm_year overflows 32-bit int -> must return NULL (0)
        for bad_ts in [1 << 62, -(1 << 62)]:
            t_val = ctypes.c_int64(bad_ts)
            tm_out = TmLinux()
            env_arr = (ctypes.c_char_p * 1)(None)
            res = fn(ctypes.byref(t_val), ctypes.byref(tm_out), env_arr)
            assert not res, f"expected NULL for overflow ts={bad_ts}, got {res}"
            checked += 1
        print(f"Host differential self-test vs glibc localtime_r: {checked}/{checked} PASS!")

if __name__ == "__main__":
    main()
