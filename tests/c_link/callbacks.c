#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
struct S { double limit; uint64_t count; int32_t sign; };
double c_map(const double *p, size_t n, double (*f)(double)) { double s = 0; for (size_t i = 0; i < n; i++) s = s * 2 + f(p[i]); return s; }
int64_t c_ints(int64_t n, int64_t (*f)(int64_t, int32_t)) { int64_t s = 0; for (int64_t i = 0; i < n; i++) s = s * 3 + f(i, (int32_t)-i); return s; }
uint64_t c_pick(const double *p, size_t n, bool (*f)(double)) { uint64_t m = 0; for (size_t i = 0; i < n; i++) m = m * 2 + (f(p[i]) ? 1 : 0); return m; }
float c_f32(float a, float (*f)(float, double)) { return f(a, 0.5) + f(0.25f, a); }
/* C writes the record between two calls, and reads what Blood wrote. */
uint64_t c_state(struct S *s, void (*f)(struct S *, double)) { uint64_t seen = 0; for (int i = 0; i < 4; i++) { f(s, i * 1.5); seen = seen * 100 + s->count; s->count += 10; s->sign = -s->sign; } return seen; }
/* Holds values over the calls: with -O2 they live in rbx, rbp and r12 to r15. */
int64_t c_keep(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t (*f)(int64_t)) {
  int64_t x = a * 3, y = b * 5, z = c * 7, w = d * 11, v = e * 13, s = 0;
  for (int i = 0; i < 5; i++) { s += f(x + i); x ^= y; s += f(y); y += z; z -= w; w ^= v; v += s; }
  return x + y * 3 + z * 5 + w * 7 + v * 11 + s * 13;
}
double c_regs(double (*f)(int64_t, double, int32_t, double, uint64_t, float, int64_t, double)) { return f(1, 2.5, -3, 4.5, 5, 6.5f, 7, 8.5); }
