#include "c_abi.h"
#include <assert.h>
#include <stdarg.h>
#include <string.h>

struct Pair change(struct Pair p) { return (struct Pair){p.y, p.x}; }
struct Mixed changeMixed(struct Mixed p) {
    p.weight *= 2;
    p.key += 3;
    return p;
}
struct Large changeLarge(struct Large p) {
    p.data = changeMixed(p.data);
    p.count++;
    return p;
}
static int twice(int x) { return x * 2; }
int (*pick(void))(int) { return twice; }
int visit(int (*f)(int), int x) { return f(x); }
int consume(int tag, ...) {
    va_list ap;
    va_start(ap, tag);
    assert(va_arg(ap, int) == -5);
    assert(va_arg(ap, int) == 65000);
    assert(va_arg(ap, int) == 1);
    assert(va_arg(ap, double) == 1.25);
    assert(strcmp(va_arg(ap, const char *), "Elite") == 0);
    va_end(ap);
    return tag;
}
int spill(int a, int b, int c, int d, int e, int f, struct Mixed m, double tail) {
    assert(a + b + c + d + e + f == 21);
    assert(m.weight == 2.5 && tail == 7.5);
    return m.key;
}
int main(void) {
    assert(absent(NULL) && !absent(twice));
    assert(pressure() == 9);
    struct Pair p = bounce((struct Pair){3, 9});
    assert(p.x == 9 && p.y == 3);
    struct Mixed m = roundMixed((struct Mixed){1.5, 4});
    assert(m.weight == 3 && m.key == 7);
    struct Mixed via = applyMixed(getTransform(), m);
    assert(via.weight == 6 && via.key == 10);
    struct Large l = roundLarge((struct Large){m, 12345678900LL});
    assert(l.data.weight == 6 && l.data.key == 10 && l.count == 12345678901LL);
    assert(run(twice) == 5 && callback()(4) == 12 && indirect() == 10);
    assert(promotions(-5, 65000, 1.25f) == 7);
}
