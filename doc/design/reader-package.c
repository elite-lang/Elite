// 06.3: Model the residual generator after fixing pixelAt and the ABI.
// Host-side link experiment, not generated Elite code.
#include <stddef.h>
#include <stdint.h>

typedef struct { size_t stride; } Reader;

int make_reader(size_t stride, Reader *out) {
    if (!stride) return 0;
    out->stride = stride;
    return 1;
}

// Assumes a valid span. Return null unless the complete pixel fits.
const unsigned char *pixel_at(Reader r, const unsigned char *base,
                              size_t bytes, size_t i) {
    if (!r.stride || i >= bytes / r.stride) return NULL;
    return base + i * r.stride;
}

static unsigned char image[16];
#ifdef DYNAMIC_READER
static volatile size_t input_stride = 4;
#endif

int main(void) {
    Reader r = {4};
#ifdef DYNAMIC_READER
    if (!make_reader(input_stride, &r)) return 1;
    Reader other;
    if (!make_reader(3, &other) || make_reader(0, &other)) return 2;
    if (pixel_at(other, image, sizeof image, 4) != image + 12 ||
        pixel_at(other, image, sizeof image, 5) != NULL) return 3;
#endif
    return pixel_at(r, image, sizeof image, 3) != image + 12 ||
           pixel_at(r, image, sizeof image, SIZE_MAX) != NULL;
}
