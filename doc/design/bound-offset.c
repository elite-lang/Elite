// Section 03.6. The function body is fixed by the type.
#include <stdint.h>

typedef struct { uint32_t stride; } Offset;

Offset bind_offset(uint32_t stride) {
    return (Offset){stride};
}

uint32_t apply_offset(Offset f, uint32_t index) {
    return index * f.stride;
}

#ifdef TEST_OFFSET
int main(void) {
    Offset a = bind_offset(4), b = bind_offset(8);
    return !(apply_offset(a, 3) == 12 && apply_offset(b, 3) == 24
             && apply_offset(a, 0) == 0);
}
#endif
