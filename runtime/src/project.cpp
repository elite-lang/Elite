#include "stdlib_api.h"

// Native drivers and the compiler DSO can each link their own static runtime.
// Allocate results and drop callback returns in the driver's ownership domain.
EliteString elite_compile_project(EliteString path, EliteString root, EliteRead read,
                                  EliteFiles files, EliteLocate locate,
                                  void* graph, EliteVisit visit) noexcept {
    return elite_compile_project_impl(path.data(), root.data(), read, files, locate, graph, visit,
                                      elite_string_slice, elite_string_free);
}
