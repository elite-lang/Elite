#pragma once

#include "AST/EliteNodes.h"
#include <string>
#include <span>
#include "IR/Declaration.h"
#include <llvm/IR/Module.h>

namespace Elite::CodeGen {
// The caller owns the context and must keep it alive for the lifetime of the module.
std::unique_ptr<llvm::Module> lower(const IR::Module&, llvm::LLVMContext&,
                                    std::span<const IR::Module* const> dependencies = {});
std::string emitIR(const IR::Module&, std::span<const IR::Module* const> dependencies = {});
// Emit verified LLVM IR. Unsupported or inconsistent ASTs throw std::invalid_argument.
std::string emitIR(const AST::Module& module);
std::string emitIR(const AST::Program& program);
}
