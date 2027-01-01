#pragma once

#include <llvm-c/Analysis.h>
#include <llvm-c/Core.h>
#include <memory>
#include <stdexcept>
#include <string>

namespace Elite::CodeGen {
using LLVMMessage = std::unique_ptr<char, decltype(&LLVMDisposeMessage)>;

// Borrow the module and release the diagnostic even on successful verification.
template<class Exception>
void verifyModule(LLVMModuleRef module, const char* prefix) {
    char* message = nullptr;
    const auto invalid = LLVMVerifyModule(module, LLVMReturnStatusAction, &message);
    LLVMMessage diagnostics(message, LLVMDisposeMessage);
    if (invalid) throw Exception(std::string(prefix) + (message ? message : "Invalid LLVM IR"));
}
}
