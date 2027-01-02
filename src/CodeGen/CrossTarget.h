#pragma once
#include <llvm-c/Core.h>
#include <llvm-c/TargetMachine.h>
#include <llvm/TargetParser/Triple.h>
#include <cstdlib>
#include <stdexcept>
#include <string>

namespace EliteTarget {
inline const char* triple() {
    auto value = std::getenv("ELITE_TARGET_TRIPLE");
    return value && *value ? value : nullptr;
}

inline std::string layout() {
    static const bool initialized = [] {
        LLVMInitializeAllTargetInfos();
        LLVMInitializeAllTargets();
        LLVMInitializeAllTargetMCs();
        LLVMInitializeAllAsmPrinters();
        return true;
    }();
    (void)initialized;
    LLVMTargetRef target = nullptr;
    char* error = nullptr;
    if (LLVMGetTargetFromTriple(triple(), &target, &error)) {
        std::string message(error);
        LLVMDisposeMessage(error);
        throw std::invalid_argument(message);
    }
    auto machine = LLVMCreateTargetMachine(target, triple(), "generic", "", LLVMCodeGenLevelDefault,
                                           LLVMRelocPIC, LLVMCodeModelDefault);
    if (!machine) throw std::runtime_error("Cannot create LLVM target machine");
    auto data = LLVMCreateTargetDataLayout(machine);
    LLVMDisposeTargetMachine(machine);
    auto raw = LLVMCopyStringRepOfTargetData(data);
    std::string result(raw);
    LLVMDisposeMessage(raw);
    LLVMDisposeTargetData(data);
    return result;
}

// Called once at driver startup, before parsing imports or computing cache keys.
inline void configure() {
    if (!triple()) return;
    llvm::Triple t(llvm::Triple::normalize(triple()));
    auto arch = t.isAArch64() ? "ARM64" : t.isARM() || t.isThumb() ? "ARM" :
                t.getArch() == llvm::Triple::x86_64 ? "X86_64" :
                t.getArch() == llvm::Triple::x86 ? "X86" :
                t.getArch() == llvm::Triple::riscv32 ? "RV32" : t.getArch() == llvm::Triple::riscv64 ? "RV64" : "";
    auto os = t.isOSWindows() ? "Windows" : t.isMacOSX() ? "MacOS" : t.isOSLinux() ? "Linux" : "";
    if (!*os || !*arch) throw std::invalid_argument("Unsupported ELITE_TARGET_TRIPLE");
    auto put = [](const char* key, const char* value) {
#ifdef _WIN32
        if (_putenv_s(key, value))
#else
        if (setenv(key, value, 1))
#endif
            throw std::runtime_error("Cannot configure target");
    };
    put("ELITE_TARGET_TRIPLE", t.str().c_str());
    put("ELITE_TARGET_OS", os);
    put("ELITE_TARGET_ARCH", arch);
    put("ELITE_TARGET_ABI", t.isWindowsGNUEnvironment() ? "GNU" : t.isOSWindows() ? "MSVC" :
        t.isMacOSX() ? "Darwin" : t.isMusl() ? "Musl" : t.isARM() || t.isThumb() ? "EABI" : "SysV");
    auto data = LLVMCreateTargetData(layout().c_str());
    put("ELITE_TARGET_POINTER_WIDTH", LLVMPointerSize(data) == 4 ? "32" : "64");
    put("ELITE_TARGET_ENDIAN", LLVMByteOrder(data) == LLVMLittleEndian ? "Little" : "Big");
    LLVMDisposeTargetData(data);
}
}
