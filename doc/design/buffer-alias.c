#include <stddef.h>

void scale(float *dst, const float *src, size_t n) {
    for (size_t i = 0; i < n; ++i) dst[i] = 2 * src[i];
}

void scale_disjoint(float *restrict dst, const float *restrict src, size_t n) {
    for (size_t i = 0; i < n; ++i) dst[i] = 2 * src[i];
}
