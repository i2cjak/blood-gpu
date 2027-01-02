#include <stdint.h>
int64_t t_go(int64_t n, int64_t (*f)(int64_t)) { int64_t s = 0; for (int64_t i = n; i >= 0; i--) s += f(i); return s; }
