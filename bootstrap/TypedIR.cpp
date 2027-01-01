// Stage 0 adapter for the B9 experiment. All node handles borrow one IRContext.
#include "CodeGen/Entry.h"
#include "CodeGen/LLVMMessage.h"
#include "IR/Traversal.h"
#include "Parser/EliteGrammar.h"
#include <llvm-c/Core.h>
#include <iostream>

using namespace Elite;
using namespace Elite::IR;

static bool i32(const Type& t) {
    auto* i = dynamic_cast<const IntegerType*>(&t);
    return i && i->bits == 32 && i->isSigned;
}

extern "C" {
int elite_lower_i32(const Module*, LLVMContextRef, LLVMModuleRef, LLVMBuilderRef);

const IRNode* elite_ir_function(const Module* m, int index) {
    return index >= 0 && static_cast<size_t>(index) < m->members.size() ? m->members[index] : nullptr;
}

int elite_ir_arity(const IRNode* node) {
    auto* fn = dynamic_cast<const FunctionDecl*>(node);
    if (!fn || !fn->body || !fn->isPublic || !fn->captures.empty() || fn->parameters.size() > 1 ||
        fn->function.signature.convention != Convention::C || !i32(fn->function.signature.result) ||
        (!fn->parameters.empty() && !i32(fn->parameters.front()->type)) ||
        fn->function.name.empty() || fn->function.name.starts_with("llvm.") ||
        fn->function.name.find('\0') != std::string::npos) return -1;
    return static_cast<int>(fn->parameters.size());
}

const char* elite_ir_name(const IRNode* node) {
    if (auto* fn = dynamic_cast<const FunctionDecl*>(node)) return fn->function.name.c_str();
    if (auto* call = dynamic_cast<const DirectCallExpr*>(node)) return call->function.name.c_str();
    return "";
}

const IRNode* elite_ir_body(const IRNode* node) {
    auto* fn = dynamic_cast<const FunctionDecl*>(node);
    if (!fn || !fn->body || !fn->body->onFallthrough.empty() || fn->body->statements.size() != 1)
        return nullptr;
    auto* ret = dynamic_cast<const ReturnStmt*>(fn->body->statements.front());
    return ret && ret->onExit.empty() ? ret->result : nullptr;
}

const char* elite_ir_op(const IRNode* node) {
    if (auto* cmp = dynamic_cast<const CompareExpr*>(node)) {
        if (i32(cmp->left.type) && i32(cmp->right.type)) {
            if (cmp->operation == CompareOp::Equal) return "eq";
            if (cmp->operation == CompareOp::Less) return "lt";
        }
        return "unsupported";
    }
    auto* value = dynamic_cast<const ValueExpr*>(node);
    if (!value || !i32(value->type)) return "unsupported";
    if (dynamic_cast<const IntegerConstant*>(node)) return "integer";
    if (auto* load = dynamic_cast<const LoadExpr*>(node))
        if (dynamic_cast<const ParameterRefExpr*>(&load->place)) return "parameter";
    if (auto* block = dynamic_cast<const BlockExpr*>(node))
        if (block->body.statements.empty() && block->body.onFallthrough.empty()) return "block";
    if (dynamic_cast<const ConditionalExpr*>(node)) return "conditional";
    if (auto* call = dynamic_cast<const DirectCallExpr*>(node))
        if (!dynamic_cast<const IntrinsicCallExpr*>(node) && call->typeArguments.empty() &&
            call->arguments.size() <= 1) return "call";
    if (auto* binary = dynamic_cast<const BinaryExpr*>(node)) {
        if (binary->operation == BinaryOp::Add) return "add";
        if (binary->operation == BinaryOp::Subtract) return "sub";
        if (binary->operation == BinaryOp::Multiply) return "mul";
    }
    return "unsupported";
}

const IRNode* elite_ir_operand(const IRNode* node, int index) {
    if (auto* block = dynamic_cast<const BlockExpr*>(node))
        return index == 0 ? &block->result : nullptr;
    const IRNode* result = nullptr;
    forEachChild(*node, [&](const IRNode& child) {
        if (index-- == 0) result = &child;
    });
    return result;
}

int64_t elite_ir_integer(const IRNode* node) {
    return static_cast<const IntegerConstant*>(node)->value;
}
}

int main(int argc, char** argv) {
    if (argc != 2) return 2;
    try {
        IRContext ir;
        auto path = std::filesystem::canonical(argv[1]);
        auto modules = Translater::compileSource(ir, path, Sdf::eliteParser());
        auto program = CodeGen::selectProgram(path, modules, true, true, Translater::importRoot(path));
        if (!program.dependencies.empty()) throw std::invalid_argument("Expected a single source module");
        verify(*program.root);
        std::unique_ptr<LLVMOpaqueContext, decltype(&LLVMContextDispose)> ctx(LLVMContextCreate(), LLVMContextDispose);
        std::unique_ptr<LLVMOpaqueModule, decltype(&LLVMDisposeModule)> module(
            LLVMModuleCreateWithNameInContext("bootstrap", ctx.get()), LLVMDisposeModule);
        std::unique_ptr<LLVMOpaqueBuilder, decltype(&LLVMDisposeBuilder)> builder(
            LLVMCreateBuilderInContext(ctx.get()), LLVMDisposeBuilder);
        int status = elite_lower_i32(program.root, ctx.get(), module.get(), builder.get());
        if (status == 1) throw std::invalid_argument("Unsupported function signature or declaration");
        if (status == 2) throw std::invalid_argument("Duplicate function name");
        if (status) throw std::invalid_argument("Unsupported function body or expression");
        CodeGen::verifyModule<std::logic_error>(module.get(), "Invalid LLVM IR: ");
        CodeGen::LLVMMessage result(LLVMPrintModuleToString(module.get()), LLVMDisposeMessage);
        if (!result) throw std::runtime_error("LLVM failed to print module");
        std::cout << result.get();
        return std::cout ? 0 : 1;
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
