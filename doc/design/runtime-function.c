// Companion to 03.5. A C model, not output from the Elite compiler.
#include <stdint.h>
#include <stdio.h>
#include <inttypes.h>
#include <stdbool.h>

typedef uint32_t U;
typedef struct { U (*entry)(U stride, U index); U stride; } Offset;
static U offset_body(U stride, U index) { return index * stride; }
Offset make_offset(U stride) { return (Offset){offset_body, stride}; }

enum { LIMIT = 8 };
typedef struct { char op; U arg; } Step;
typedef struct { size_t count; Step steps[LIMIT]; } Body;
typedef struct { U (*entry)(const Body *, U); Body body; } Function;

// Only internally constructed, validated bodies reach this entry.
static U run(const Body *body, U x) {
    for (size_t i = 0; i < body->count; ++i) {
        Step s = body->steps[i];
        switch (s.op) {
            case '*': x *= s.arg; break;
            case '+': x += s.arg; break;
            case '^': x ^= s.arg; break;
        }
    }
    return x;
}

// Each input character generates one instruction with an embedded constant.
static bool build(const char *spec, U stride, Function *out) {
    Function f = {.entry = run};
    for (; *spec; ++spec) {
        if (f.body.count == LIMIT) return false;
        U k;
        switch (*spec) {
            case '*': k = stride; break;
            case '+': k = 2; break;
            case '^': k = 1; break;
            default: return false;
        }
        f.body.steps[f.body.count++] = (Step){*spec, k};
    }
    *out = f;
    return true;
}

int main(int argc, char **argv) {
    Offset a = make_offset(4), b = make_offset(8);
    Function f;
    if (argc != 2 || !build(argv[1], a.stride, &f)) return 2;
    printf("%" PRIu32 " %" PRIu32 " %" PRIu32 "\n",
           a.entry(a.stride, 3), b.entry(b.stride, 3), f.entry(&f.body, 3));
    return 0;
}
