#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
typedef struct { bool ready; int32_t value; } Flag;
typedef struct { int32_t x, y; } Pair;
_Static_assert(offsetof(Flag, value) == 4 && sizeof(Flag) == 8, "unexpected layout");
typedef struct { bool x, y, z; } Bits;
extern Bits change(Bits);
extern Flag toggle(Flag, int32_t);
extern Pair swap(Pair);
extern int32_t step(Pair *, int32_t, int32_t (*)(Pair *));
static int32_t bump(Pair *p) { return ++p->y; }
extern Pair transform(Pair (*)(Pair, int32_t *), Pair, int32_t *);
static Pair adjust(Pair p, int32_t *n) {
    *n += p.y;
    return (Pair){p.x + *n, p.y};
}
int main(void) {
    Bits bits = change((Bits){true, false, false});
    if (bits.x || !bits.y || !bits.z) return 1;
    Flag a = toggle((Flag){true, -17}, 10);
    Flag b = toggle(a, 49);
    Pair items[] = {{1, 42}, {2, 0}, {3, 39}};
    if (step(items, 2, bump) != 42 || items[2].y != 40) return 4;
    if (step(items + 1, -1, bump) != 42 || items[0].y != 43) return 5;
    int32_t n = 30;
    Pair r = transform(adjust, (Pair){7, 5}, &n);
    if (n != 35 || r.x != 42 || r.y != 5) return 2;
    if (transform(NULL, r, &n).x != 42 || transform(adjust, r, NULL).y != 5) return 3;
    Pair p = swap((Pair){-123, 789});
    return a.ready || a.value != -7 || !b.ready || b.value != 42 || p.x != 789 || p.y != -123;
}
