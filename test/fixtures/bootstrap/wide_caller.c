#include <stdbool.h>
#include <stdint.h>
typedef struct { int32_t a, b, c; } Triple;
typedef struct { int32_t a, b, c, d; } Quad;
typedef struct { Triple left, right; } Large;
extern Triple rotate(Triple, bool);
extern Quad reverse(Quad);
extern Large big(Large, int32_t);
extern int32_t spill(int32_t, int32_t, int32_t, int32_t, int32_t, Triple, int32_t);
extern Large hidden(int32_t, int32_t, int32_t, int32_t, Triple, int32_t);

static bool same(Triple t, int a, int b, int c) {
    return t.a == a && t.b == b && t.c == c;
}

int main(void) {
    Triple t = {-8, 17, 101};
    if (!same(rotate(t, true), 101, -8, 17)) return 1;
    if (!same(rotate(t, false), -8, 17, 101)) return 2;
    Quad q = reverse((Quad){1, 2, 3, 4});
    if (q.a != 4 || q.b != 3 || q.c != 2 || q.d != 1) return 3;
    Large x = hidden(1, 2, 3, 4, t, -9);
    if (!same(x.left, -8, 17, 101) || !same(x.right, 3, 7, -9)) return 4;
    Large y = big(x, 50);
    if (!same(y.left, 42, 17, 101) || !same(y.right, -9, 3, 7) || x.left.a != -8) return 5;
    return spill(1, 2, 3, 4, 5, t, 7) != 132;
}
