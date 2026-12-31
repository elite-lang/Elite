#include <stdint.h>

extern double compute(int8_t x, double scale, int32_t *out);
int8_t adjust(int8_t x) { return x - 2; }

struct Packet { int8_t tag; int32_t count; double scale; };
extern double update(struct Packet *);

int main(void) {
    struct Packet packet = {-2, 10, 1.5};
    if (update(&packet) != 12.0 || packet.count != 8 || packet.tag != -2 || packet.scale != 1.5)
        return 1;
    int32_t out = 0;
    double result = compute(-5, 1.5, &out);
    return result != -10.5 || out != -7;
}
