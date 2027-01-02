#include "stdlib_api.h"
#include <cerrno>
#include <charconv>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <string>

extern "C" int32_t elite_parse_float(const char* text, double* value) noexcept {
    *value = 0;
    if (!text || !*text) return EINVAL;
    if (text[0] == ' ' || text[0] == '\t' || text[0] == '\n' || text[0] == '\r') return EINVAL;
    auto n = std::strlen(text);
    if (text[n - 1] == ' ' || text[n - 1] == '\t' || text[n - 1] == '\n' || text[n - 1] == '\r')
        return EINVAL;
    errno = 0;
    char* end = nullptr;
    double parsed = std::strtod(text, &end);
    if (end != text + n) return EINVAL;
    if (errno == ERANGE && std::isinf(parsed)) return ERANGE;
    *value = parsed;
    return 0;
}

extern "C" int32_t elite_float_class(double value) noexcept {
    if (std::isnan(value)) return 1;
    if (std::isinf(value)) return 2;
    return 0;
}

extern "C" const char* elite_format_float(double value) noexcept {
    char buffer[64];
    auto result = std::to_chars(buffer, buffer + sizeof buffer, value);
    if (result.ec != std::errc{}) return "";
    return elite_string_slice(buffer, static_cast<int32_t>(result.ptr - buffer));
}
