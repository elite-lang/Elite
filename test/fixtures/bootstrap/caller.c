#include <stdbool.h>
#include <stdint.h>
extern bool gate(bool ok, int32_t n, bool flip);
int main(void) {
    for (int ok = 0; ok <= 1; ++ok)
        for (int n = 1; n <= 3; ++n)
            for (int flip = 0; flip <= 1; ++flip)
                if (gate(ok, n, flip) != (flip ? !ok : ok && n == 2)) return 1;
    return 0;
}
