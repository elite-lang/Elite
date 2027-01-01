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
    return fn ? fn->body : nullptr;
}

// Symbols are stable opaque keys, even when source names are shadowed.
const IRNode* elite_ir_binding(const IRNode* node) {
    if (auto* decl = dynamic_cast<const VariableDeclStmt*>(node)) return &decl->variable;
    if (auto* loop = dynamic_cast<const LoopStmt*>(node)) return &loop->label;
    if (auto* jump = dynamic_cast<const JumpStmt*>(node)) return &jump->target;
    const PlaceExpr* place = nullptr;
    if (auto* load = dynamic_cast<const LoadExpr*>(node)) place = &load->place;
    if (auto* assign = dynamic_cast<const AssignExpr*>(node)) place = &assign->target;
    if (auto* post = dynamic_cast<const PostfixExpr*>(node)) place = &post->target;
    auto* local = dynamic_cast<const LocalRefExpr*>(place);
    return local && i32(local->type) ? &local->variable : nullptr;
}

const IRNode* elite_ir_cleanup(const IRNode* node, int index) {
    const Cleanups* actions = nullptr;
    if (auto* block = dynamic_cast<const BlockStmt*>(node)) actions = &block->onFallthrough;
    if (auto* ret = dynamic_cast<const ReturnStmt*>(node)) actions = &ret->onExit;
    if (auto* jump = dynamic_cast<const JumpStmt*>(node)) actions = &jump->onExit;
    if (!actions || index < 0 || static_cast<size_t>(index) >= actions->size()) return nullptr;
    return &(*actions)[index]->action;
}

const char* elite_ir_op(const IRNode* node) {
    if (dynamic_cast<const BlockStmt*>(node)) return "statements";
    if (dynamic_cast<const CleanupStmt*>(node)) return "defer";
    if (dynamic_cast<const ReturnStmt*>(node)) return "return";
    if (dynamic_cast<const ExprStmt*>(node)) return "expression";
    if (dynamic_cast<const IfStmt*>(node)) return "if";
    if (dynamic_cast<const ForStmt*>(node)) return "for";
    if (auto* loop = dynamic_cast<const WhileStmt*>(node)) {
        if (loop->test == WhileStmt::Test::While) return "while";
        return loop->test == WhileStmt::Test::DoWhile ? "doWhile" : "doUntil";
    }
    if (dynamic_cast<const BreakStmt*>(node)) return "break";
    if (dynamic_cast<const ContinueStmt*>(node)) return "continue";
    if (auto* decl = dynamic_cast<const VariableDeclStmt*>(node))
        return i32(decl->variable.type) ? "local" : "unsupported";
    if (dynamic_cast<const AssignExpr*>(node) && elite_ir_binding(node)) return "assign";
    if (auto* post = dynamic_cast<const PostfixExpr*>(node); post && elite_ir_binding(node))
        return post->operation == BinaryOp::Add ? "increment" : "decrement";
    if (auto* flag = dynamic_cast<const BoolConstant*>(node)) return flag->value ? "true" : "false";
    if (auto* cmp = dynamic_cast<const CompareExpr*>(node)) {
        if (i32(cmp->left.type) && i32(cmp->right.type)) {
            if (cmp->operation == CompareOp::Equal) return "eq";
            if (cmp->operation == CompareOp::NotEqual) return "ne";
            if (cmp->operation == CompareOp::Greater) return "gt";
            if (cmp->operation == CompareOp::GreaterEqual) return "ge";
            if (cmp->operation == CompareOp::LessEqual) return "le";
            if (cmp->operation == CompareOp::Less) return "lt";
        }
        return "unsupported";
    }
    auto* value = dynamic_cast<const ValueExpr*>(node);
    if (!value || !i32(value->type)) return "unsupported";
    if (dynamic_cast<const IntegerConstant*>(node)) return "integer";
    if (auto* load = dynamic_cast<const LoadExpr*>(node)) {
        if (dynamic_cast<const ParameterRefExpr*>(&load->place)) return "parameter";
        if (elite_ir_binding(node)) return "read";
    }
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
    // Keep cleanup edges out of ordinary statement order. Optional fields
    // retain their indices even when they are absent.
    if (auto* block = dynamic_cast<const BlockStmt*>(node))
        return index >= 0 && static_cast<size_t>(index) < block->statements.size() ? block->statements[index] : nullptr;
    if (auto* decl = dynamic_cast<const VariableDeclStmt*>(node)) return index == 0 ? decl->initializer : nullptr;
    if (auto* ret = dynamic_cast<const ReturnStmt*>(node)) return index == 0 ? ret->result : nullptr;
    if (auto* assign = dynamic_cast<const AssignExpr*>(node)) return index == 0 ? &assign->value : nullptr;
    if (auto* loop = dynamic_cast<const WhileStmt*>(node)) {
        if (index == 0) return &loop->condition;
        if (index == 1) return &loop->body;
        if (auto* counted = dynamic_cast<const ForStmt*>(loop)) {
            if (index == 2) return &counted->init;
            if (index == 3) return &counted->step;
        }
        return nullptr;
    }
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
