// Linked only into the closure replacement test. This program allocates
// exclusively through the generated closure runtime.
#include <cstddef>
#include <cstdio>
#include <cstdlib>

extern "C" void* __real_calloc(std::size_t, std::size_t);
extern "C" void __real_free(void*);
extern "C" int __real_main();

static int live;
static int peak;

extern "C" void* __wrap_calloc(std::size_t n, std::size_t size) {
    void* p = __real_calloc(n, size);
    if (p && ++live > peak) peak = live;
    return p;
}

extern "C" void __wrap_free(void* p) {
    if (p && --live < 0) std::abort();
    __real_free(p);
}

extern "C" int __wrap_main() {
    int result = __real_main();
    if (live != 0 || peak < 1 || peak > 2) {
        std::fprintf(stderr, "Expected at most two live snapshots and none on exit, peak=%d live=%d\n", peak, live);
        return 1;
    }
    return result;
}
