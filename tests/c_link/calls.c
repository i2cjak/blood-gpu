#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#include <emmintrin.h>
double k_mix9(int64_t a, double x, int32_t b, double y, uint64_t c, float z, int64_t d, double w, int64_t e) {
  return a * 1.0 + x * 10 + b * 100.0 + y * 1000 + c * 10000.0 + z * 100000 + d * 1000000.0 + w * 10000000 + e * 100000000.0;
}
double k_eight(double a, double b, double c, double d, double e, double f, double g, double h) { return a - b * 2 + c * 3 - d * 4 + e * 5 - f * 6 + g * 7 - h * 8; }
float k_f32(float a, float b) { return a / b; }
float k_back32(float a) { return a; }
double k_back(double a) { return a; }
int32_t k_sign(double a) { return __builtin_signbit(a) ? -7 : 7; }
int8_t k_small(int32_t a) { return (int8_t)a; }
uint8_t k_byte(uint64_t a) { return (uint8_t)a; }
uint16_t k_u16(uint64_t a) { return (uint16_t)a; }
bool k_less(double a, double b) { return a < b; }
bool k_not(bool a) { return !a; }
double k_sum(const double *p, size_t n) { double s = 0; for (size_t i = 0; i < n; i++) s += p[i]; return s; }
void k_scale(double *p, size_t n, double by) { for (size_t i = 0; i < n; i++) p[i] *= by; }
uint64_t k_bytes(const uint8_t *p, size_t n) { uint64_t s = 0; for (size_t i = 0; i < n; i++) s = s * 31 + p[i]; return s; }
void k_fill(uint8_t *p, size_t n, int32_t v) { for (size_t i = 0; i < n; i++) p[i] = (uint8_t)(v + i); }
void k_bump(int32_t *a, double *x) { *a -= 5; *x *= 2; }
struct P { int32_t a; double x; uint8_t b; float f; };
void k_rec(struct P *p) { p->a = -p->a; p->x += 0.5; p->b ^= 0xff; p->f *= 2; }
double k_read(const struct P *p) { return p->a + p->x + p->b + p->f; }
/* Needs a stack aligned to 16 bytes: a stray call faults in the aligned store. */
__attribute__((noinline)) double k_sse(double a, double b) {
  volatile __m128d v; _mm_store_pd((double *)&v, _mm_set_pd(a, b));
  return ((volatile double *)&v)[0] * 2 + ((volatile double *)&v)[1] + (double)(((uintptr_t)&v) & 15);
}
int64_t k_count(void) { static int64_t n; return ++n; }
static const char *const words[] = {"zero", "one", "two"};
uint64_t k_word(uint64_t i) { const char *s = words[i % 3]; uint64_t n = 0; while (s[n]) n++; return n * 1000 + (unsigned char)s[0]; }
static char big[1 << 20];
uint64_t k_bss(uint64_t i) { uint64_t old = (unsigned char)big[i]; big[i] = 9; return old * 10 + (unsigned char)big[i]; }
/* clang makes calls of memcpy, memset and strlen out of these. */
struct Big { uint64_t v[64]; };
static __attribute__((noinline)) struct Big twice(struct Big b) { for (int i = 0; i < 64; i++) b.v[i] *= 2; return b; }
uint64_t k_copy(uint64_t a) { struct Big b = {{0}}, c; for (int i = 0; i < 64; i++) b.v[i] = a + i; c = twice(b); b = c; return b.v[63] + c.v[0]; }
