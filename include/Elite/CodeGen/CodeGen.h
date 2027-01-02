#pragma once

#include "AST/EliteNodes.h"
#include <string>
#include <span>
#include "IR/Declaration.h"
#include <llvm/IR/Module.h>

namespace Elite::CodeGen {
// All sizes and offsets are in bytes. Offsets follow declaration order.
struct StructLayout {
    std::uint64_t size;
    std::uint64_t alignment;
    std::vector<std::uint64_t> offsets;
};
StructLayout layoutOf(const IR::StructDecl&, const llvm::DataLayout&);
std::unique_ptr<llvm::Module> lower(const IR::Module&, llvm::LLVMContext&, const llvm::DataLayout&,
                                    std::span<const IR::Module* const> dependencies = {});
// Export public functions and external prototypes of the entry module.
std::string emitCHeader(const IR::Module&);
// The caller owns the context and must keep it alive for the lifetime of the module.
std::unique_ptr<llvm::Module> lower(const IR::Module&, llvm::LLVMContext&,
                                    std::span<const IR::Module* const> dependencies = {});
void optimize(std::unique_ptr<llvm::Module>&, int level);
std::string emitIR(const IR::Module&, std::span<const IR::Module* const> dependencies = {}, int level = 0);
// Emit verified LLVM IR. Unsupported or inconsistent ASTs throw std::invalid_argument.
std::string emitIR(const AST::Module& module);
std::string emitIR(const AST::Program& program);
}
