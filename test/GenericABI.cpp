#include <array>
#include <cstdint>

// Stand in for a module loaded after the Elite library was compiled. Neither
// payload layout nor descriptor occurs among combine's type tests.
extern "C" void forward(const std::uint64_t*, const void*, const void*, void*);

extern "C" const std::uint64_t integerType asm("__elite.type.Int32");

int main() {
    std::int32_t left = 40, right = 2, sum = 0;
    forward(&integerType, &left, &right, &sum);
    if (sum != 42) return 1;
    // The same layout under an unrelated descriptor must take the default branch.
    const std::uint64_t other = sizeof(left);
    forward(&other, &left, &right, &sum);
    if (sum != left) return 2;

    std::array<unsigned char, 37> a{}, b{}, result{};
    a.front() = 42;
    a.back() = 99;
    const std::uint64_t descriptor = a.size();
    forward(&descriptor, a.data(), b.data(), result.data());
    return result != a;
}
