#include <stdint.h>

extern double compute(int8_t x, double scale, int32_t *out);
int8_t adjust(int8_t x) { return x - 2; }

int main(void) {
    int32_t out = 0;
    double result = compute(-5, 1.5, &out);
    return result != -10.5 || out != -7;
}
