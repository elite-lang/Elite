#include "stdlib_api.h"

// Linked only for native executables via --wrap=main. Keep the Elite entry
// signature identical to the JIT's zero-argument main.
extern "C" int __real_main();
extern "C" int __wrap_main(int argc, char** argv) {
    if (argc > 0) elite_set_args(argc - 1, argv + 1);
    return __real_main();
}
