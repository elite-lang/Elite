#pragma once
#include "Type.h"
#include "Parser/BuildSettings.h"
#include <algorithm>
#include <string_view>

namespace Elite::IR {
// Keep target checks independent
// of LLVM so --check and native code generation enforce the same contract.
#if defined(__riscv)
inline constexpr unsigned registerBits = __riscv_xlen;
#else
inline constexpr unsigned registerBits = sizeof(void*) * 8;
#endif

#if defined(__x86_64__) || defined(__i386__) || defined(_M_X64) || defined(_M_IX86)
inline constexpr std::string_view hostFamily = "x86";
#elif defined(__aarch64__) || defined(__arm__) || defined(_M_ARM64) || defined(_M_ARM)
inline constexpr std::string_view hostFamily = "arm";
#elif defined(__riscv)
inline constexpr std::string_view hostFamily = "riscv";
#else
inline constexpr std::string_view hostFamily = "";
#endif

inline std::string_view targetFamily() {
    if (Sdf::setting("ELITE_TARGET_TRIPLE").empty()) return hostFamily;
    auto arch = Sdf::setting("ELITE_TARGET_ARCH");
    if (arch.starts_with("ARM")) return "arm";
    if (arch.starts_with("X86")) return "x86";
    if (arch.starts_with("RV")) return "riscv";
    return "";
}

inline unsigned targetRegisterBits() {
    if (Sdf::setting("ELITE_TARGET_TRIPLE").empty()) return registerBits;
    return Sdf::setting("ELITE_TARGET_POINTER_WIDTH") == "32" ? 32 : 64;
}

struct Builtin {
    std::string_view name;
    std::string_view llvmName;
    unsigned arity;
};

inline constexpr Builtin operations[] = {
    {"popcount", "llvm.ctpop", 1}, {"clz", "llvm.ctlz", 1},
    {"ctz", "llvm.cttz", 1}, {"bswap", "llvm.bswap", 1},
    {"bitreverse", "llvm.bitreverse", 1},
    {"rotate_left", "llvm.fshl", 2}, {"rotate_right", "llvm.fshr", 2},
    {"x86.pause", "llvm.x86.sse2.pause", 0}, {"x86.rdtsc", "llvm.x86.rdtsc", 0},
    {"riscv.rdcycle", "rdcycle $0", 0}, {"riscv.wfi", "wfi", 0},
    {"riscv.fence", "fence rw, rw", 0},
    {"arm.yield", "yield", 0}, {"arm.wfi", "wfi", 0},
};

inline Builtin checkBuiltin(std::string_view tag, const FunctionType* sig = nullptr) {
    auto invalid = [&] { throw std::invalid_argument("Invalid builtin signature: " + std::string(tag)); };
    auto target = [](std::string_view family) {
        if (family.empty() || family != targetFamily())
            throw std::invalid_argument("Unsupported builtin target: " + std::string(family));
    };
    if (tag.starts_with("$asm:")) {
        tag.remove_prefix(5);
        auto split = tag.find(':');
        if (split == tag.npos || split + 1 == tag.size())
            throw std::invalid_argument("Expected @asm(\"x86:...\", \"arm:...\" or \"riscv:...\")");
        target(tag.substr(0, split));
        auto code = tag.substr(split + 1);
        if (sig) {
            auto reg = [](const Type* t) {
                auto i = dynamic_cast<const IntegerType*>(t);
                return i && (i->bits == 32 || (i->bits == 64 && targetRegisterBits() == 64));
            };
            bool output = sig->result.kind != TypeKind::Void;
            if ((output && !reg(&sig->result)) || sig->parameters.size() > 4 ||
                !std::ranges::all_of(sig->parameters, reg)) invalid();
            bool written = !output;
            for (size_t i = 0; i < code.size(); ++i) {
                if (code[i] != '$') continue;
                if (++i == code.size()) invalid();
                if (code[i] == '$') continue;
                if (code[i] < '0' || code[i] >= '0' + int(sig->parameters.size()) + output ||
                    (i+1 < code.size() && code[i+1] >= '0' && code[i+1] <= '9')) invalid();
                written |= code[i] == '0';
            }
            if (!written) invalid();
        }
        return {"asm", code, 0};
    }
    if (!tag.starts_with("$intrinsic:")) invalid();
    tag.remove_prefix(11);
    auto op = std::ranges::find(operations, tag, &Builtin::name);
    if (op == std::end(operations))
        throw std::invalid_argument("Unknown intrinsic: " + std::string(tag));
    if (!op->arity) target(tag.substr(0, tag.find('.')));
    if (!sig) return *op;
    if (sig->parameters.size() != op->arity) invalid();
    auto i = dynamic_cast<const IntegerType*>(&sig->result);
    if (op->arity) {
        if (!i || (tag == "bswap" && i->bits % 16) ||
            !std::ranges::all_of(sig->parameters, [&](auto t) { return t == i; })) invalid();
    } else if (tag == "riscv.rdcycle") {
        // One cycle CSR read returns XLEN bits, including on RV32.
        if (!i || i->isSigned || i->bits != targetRegisterBits()) invalid();
    } else if (tag == "x86.rdtsc") {
        if (!i || i->bits != 64 || i->isSigned) invalid();
    } else if (sig->result.kind != TypeKind::Void) invalid();
    return *op;
}
}
