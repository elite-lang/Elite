// Stage 0 adapter for the B9 experiment. All node handles borrow one IRContext.
#include "CodeGen/Entry.h"
#include "CodeGen/LLVMMessage.h"
#include "IR/Traversal.h"
#include "Parser/EliteGrammar.h"
#include <llvm-c/Core.h>
#include <iostream>
#include <limits>
#include <unordered_set>

using namespace Elite;
using namespace Elite::IR;

static bool i32(const Type& t) {
    auto* i = dynamic_cast<const IntegerType*>(&t);
    return i && i->bits == 32 && i->isSigned;
}

static bool i64(const Type& t) {
    auto* i = dynamic_cast<const IntegerType*>(&t);
    return i && i->bits == 64 && i->isSigned;
}

static bool pointer(const Type& t) {
    auto* fn = dynamic_cast<const FunctionType*>(&t);
    return t.kind == TypeKind::Pointer || t.kind == TypeKind::HeapArray || (fn && fn->convention == Convention::CPointer);
}

static bool scalar(const Type& t) {
    return i32(t) || i64(t) || t.kind == TypeKind::Bool || pointer(t);
}

static const FunctionType* signatureOf(const IRNode* node) {
    if (auto* fn = dynamic_cast<const FunctionDecl*>(node)) return &fn->function.signature;
    if (auto* call = dynamic_cast<const CallExpr*>(node)) return &call->signature;
    return nullptr;
}

static const StructDecl* recordOf(const Type& type) {
    auto* record = dynamic_cast<const StructType*>(&type);
    return record ? &type.context.definition(record->symbol) : nullptr;
}

extern "C" {
int elite_lower_module(const Module*, LLVMContextRef, LLVMModuleRef, LLVMBuilderRef);

const IRNode* elite_ir_member(const Module* m, int index) {
    return index >= 0 && static_cast<size_t>(index) < m->members.size() ? m->members[index] : nullptr;
}

int elite_ir_arity(const IRNode* node) {
    if (auto* call = dynamic_cast<const CallExpr*>(node)) {
        if (call->arguments.size() > std::numeric_limits<int>::max()) return -1;
        return static_cast<int>(call->arguments.size());
    }
    auto* fn = dynamic_cast<const FunctionDecl*>(node);
    if (!fn || !fn->body || !fn->isPublic || !fn->captures.empty() || fn->parameters.size() > std::numeric_limits<int>::max() ||
        (fn->function.signature.convention != Convention::C && fn->function.signature.convention != Convention::Elite) ||
        fn->function.name.empty() || fn->function.name.starts_with("llvm.") ||
        fn->function.name.find('\0') != std::string::npos) return -1;
    return static_cast<int>(fn->parameters.size());
}

// Use LLVM attribute numbering for signatures. Record fields are zero-based.
const IRNode* elite_ir_type(const IRNode* node, int index) {
    const Type* type = nullptr;
    if (index < 0) return nullptr;
    if (auto* sig = signatureOf(node)) {
        if (static_cast<size_t>(index) > sig->parameters.size()) return nullptr;
        type = index ? sig->parameters[index - 1] : &sig->result;
    } else if (auto* record = dynamic_cast<const StructDecl*>(node)) {
        if (static_cast<size_t>(index) >= record->fields.size()) return nullptr;
        type = &record->fields[index]->type;
    } else if (auto* local = dynamic_cast<const VariableDeclStmt*>(node)) {
        type = &local->variable.type;
    } else if (auto* expr = dynamic_cast<const Expr*>(node)) {
        type = &expr->type;
    }
    if (type && type->kind == TypeKind::Struct) return recordOf(*type);
    return type;
}

const IRNode* elite_ir_pointee(const IRNode* node) {
    auto* expr = dynamic_cast<const Expr*>(node);
    auto* ptr = expr ? dynamic_cast<const PointerType*>(&expr->type) : nullptr;
    if (!ptr) return nullptr;
    if (ptr->element.kind == TypeKind::Struct) return recordOf(ptr->element);
    return &ptr->element;
}

const IRNode* elite_ir_allocated_type(const IRNode* node) {
    auto* allocation = dynamic_cast<const AllocateExpr*>(node);
    if (!allocation || allocation->dimensions.size() > 1 ||
        (!scalar(allocation->element) && allocation->element.kind != TypeKind::Struct)) return nullptr;
    if (allocation->element.kind == TypeKind::Struct) return recordOf(allocation->element);
    return &allocation->element;
}

const IRNode* elite_ir_array_element(const IRNode* node) {
    auto* index = dynamic_cast<const IndexExpr*>(node);
    auto* array = index ? dynamic_cast<const HeapArrayType*>(&index->object.type) : nullptr;
    if (!array || array->rank != 1 || index->indices.size() != 1 ||
        (!scalar(array->element) && array->element.kind != TypeKind::Struct)) return nullptr;
    if (array->element.kind == TypeKind::Struct) return recordOf(array->element);
    return &array->element;
}

int elite_ir_allocation_rank(const IRNode* node) {
    auto* allocation = dynamic_cast<const AllocateExpr*>(node);
    return allocation ? static_cast<int>(allocation->dimensions.size()) : -1;
}

int elite_ir_c_abi(const IRNode* node) {
    auto* sig = signatureOf(node);
    if (!sig || (sig->convention != Convention::C && sig->convention != Convention::CPointer)) return 0;
#if defined(__linux__) && defined(__x86_64__)
    return 1;
#else
    return -1; // C records require the supported SysV target.
#endif
}

int elite_ir_field_count(const IRNode* node) {
    auto* record = dynamic_cast<const StructDecl*>(node);
    if (!record || record->isUnion || record->fields.empty() ||
        record->fields.size() > std::numeric_limits<int>::max()) return -1;
    return static_cast<int>(record->fields.size());
}

int elite_ir_field_index(const IRNode* node) {
    auto* field = dynamic_cast<const FieldRefExpr*>(node);
    if (!field) return -1;
    auto* record = recordOf(field->object.type);
    if (record) {
        for (size_t i = 0; i < record->fields.size(); ++i)
            if (record->fields[i] == &field->field) return static_cast<int>(i);
    }
    return -1;
}

const IRNode* elite_ir_parameter(const IRNode* node, int index) {
    auto* fn = dynamic_cast<const FunctionDecl*>(node);
    return fn && index >= 0 && static_cast<size_t>(index) < fn->parameters.size() ? fn->parameters[index] : nullptr;
}

const char* elite_ir_name(const IRNode* node) {
    if (auto* record = dynamic_cast<const StructDecl*>(node)) return record->record.name.c_str();
    if (auto* fn = dynamic_cast<const FunctionDecl*>(node)) return fn->function.name.c_str();
    if (auto* call = dynamic_cast<const DirectCallExpr*>(node)) return call->function.name.c_str();
    if (auto* ref = dynamic_cast<const FunctionRefExpr*>(node)) return ref->function.name.c_str();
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
    if (auto* local = dynamic_cast<const LocalRefExpr*>(node)) return &local->variable;
    if (auto* param = dynamic_cast<const ParameterRefExpr*>(node)) return &param->variable;
    return nullptr;
}

const IRNode* elite_ir_place(const IRNode* node) {
    if (auto* addr = dynamic_cast<const AddressOfExpr*>(node)) return &addr->place;
    if (auto* load = dynamic_cast<const LoadExpr*>(node)) return &load->place;
    if (auto* assign = dynamic_cast<const AssignExpr*>(node)) return &assign->target;
    if (auto* update = dynamic_cast<const PointerUpdateExpr*>(node)) return &update->target;
    if (auto* post = dynamic_cast<const PostfixExpr*>(node)) return &post->target;
    return nullptr;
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
    if (auto* type = dynamic_cast<const Type*>(node)) {
        if (pointer(*type)) return "ptr";
        if (i64(*type)) return "i64";
        if (i32(*type)) return "i32";
        return type->kind == TypeKind::Bool ? "bool" : "unsupported";
    }
    if (dynamic_cast<const StructDecl*>(node)) return "record";
    if (dynamic_cast<const ConstructExpr*>(node)) return "construct";
    if (dynamic_cast<const FieldRefExpr*>(node)) return "field";
    if (dynamic_cast<const IndexExpr*>(node)) return elite_ir_array_element(node) ? "index" : "unsupported";
    if (dynamic_cast<const DereferenceExpr*>(node)) return "deref";
    if (dynamic_cast<const MaterializeExpr*>(node)) return "temporary";
    if (dynamic_cast<const BlockStmt*>(node)) return "statements";
    if (dynamic_cast<const CleanupStmt*>(node)) return "defer";
    if (dynamic_cast<const ReturnStmt*>(node)) return "return";
    if (dynamic_cast<const ExprStmt*>(node)) return "expression";
    if (auto* release = dynamic_cast<const FreeStmt*>(node)) {
        if (auto* array = dynamic_cast<const HeapArrayType*>(&release->target.type))
            return array->rank == 1 && (scalar(array->element) || array->element.kind == TypeKind::Struct)
                ? "free" : "unsupported";
        return release->target.type.kind == TypeKind::Pointer ? "free" : "unsupported";
    }
    if (dynamic_cast<const IfStmt*>(node)) return "if";
    if (dynamic_cast<const ForStmt*>(node)) return "for";
    if (auto* loop = dynamic_cast<const WhileStmt*>(node)) {
        if (loop->test == WhileStmt::Test::While) return "while";
        return loop->test == WhileStmt::Test::DoWhile ? "doWhile" : "doUntil";
    }
    if (dynamic_cast<const BreakStmt*>(node)) return "break";
    if (dynamic_cast<const ContinueStmt*>(node)) return "continue";
    if (dynamic_cast<const VariableDeclStmt*>(node)) return "local";
    if (dynamic_cast<const AssignExpr*>(node)) return "assign";
    if (auto* op = dynamic_cast<const PointerExpr*>(node)) {
        if (op->operation == PointerOp::Difference) return "distance";
        if (op->left.type.kind != TypeKind::Pointer) return "offsetFirst";
        return op->operation == PointerOp::Add ? "advance" : "retreat";
    }
    if (auto* update = dynamic_cast<const PointerUpdateExpr*>(node))
        return update->subtract ? "retreatAssign" : "advanceAssign";
    if (auto* post = dynamic_cast<const PostfixExpr*>(node); post && post->type.kind == TypeKind::Pointer)
        return post->operation == BinaryOp::Add ? "postAdvance" : "postRetreat";
    if (auto* post = dynamic_cast<const PostfixExpr*>(node); post && i32(post->type))
        return post->operation == BinaryOp::Add ? "increment" : "decrement";
    if (auto* flag = dynamic_cast<const BoolConstant*>(node)) return flag->value ? "true" : "false";
    if (auto* logic = dynamic_cast<const LogicalExpr*>(node))
        return logic->operation == LogicalOp::And ? "and" : "or";
    if (auto* unary = dynamic_cast<const UnaryExpr*>(node))
        if (unary->operation == UnaryOp::Not && unary->type.kind == TypeKind::Bool) return "not";
    if (auto* cmp = dynamic_cast<const CompareExpr*>(node)) {
        if (scalar(cmp->left.type) && &cmp->left.type == &cmp->right.type) {
            if (cmp->operation == CompareOp::Equal) return "eq";
            if (cmp->operation == CompareOp::NotEqual) return "ne";
            if (!i32(cmp->left.type) && !i64(cmp->left.type)) return "unsupported";
            if (cmp->operation == CompareOp::Greater) return "gt";
            if (cmp->operation == CompareOp::GreaterEqual) return "ge";
            if (cmp->operation == CompareOp::LessEqual) return "le";
            if (cmp->operation == CompareOp::Less) return "lt";
        }
        return "unsupported";
    }
    auto* value = dynamic_cast<const ValueExpr*>(node);
    if (!value || (!scalar(value->type) && value->type.kind != TypeKind::Struct)) return "unsupported";
    if (dynamic_cast<const AddressOfExpr*>(node)) return "address";
    if (dynamic_cast<const AllocateExpr*>(node))
        return elite_ir_allocated_type(node) ? "allocate" : "unsupported";
    if (dynamic_cast<const FunctionRefExpr*>(node)) return "function";
    if (dynamic_cast<const NullConstant*>(node) && pointer(value->type)) return "null";
    if (auto* call = dynamic_cast<const IndirectCallExpr*>(node))
        return call->signature.convention == Convention::CPointer ? "indirect" : "unsupported";
    if (auto* cast = dynamic_cast<const ConversionExpr*>(node)) {
        auto* from = dynamic_cast<const PointerType*>(&cast->operand.type);
        auto* to = dynamic_cast<const PointerType*>(&cast->type);
        if (cast->operation == Conversion::Upcast && from && to && from->writable &&
            !to->writable && &from->element == &to->element) return "readonlyPointer";
        if (cast->operation == Conversion::Numeric &&
            (i32(cast->type) || i64(cast->type)) && (i32(cast->operand.type) || i64(cast->operand.type)))
            return "signedCast";
    }
    if (dynamic_cast<const IntegerConstant*>(node)) return "integer";
    if (dynamic_cast<const LoadExpr*>(node)) return "read";
    if (auto* block = dynamic_cast<const BlockExpr*>(node))
        if (block->body.statements.empty() && block->body.onFallthrough.empty()) return "block";
    if (dynamic_cast<const ConditionalExpr*>(node)) return "conditional";
    if (auto* call = dynamic_cast<const DirectCallExpr*>(node))
        if (!dynamic_cast<const IntrinsicCallExpr*>(node) && call->typeArguments.empty()) return "call";
    if (auto* binary = dynamic_cast<const BinaryExpr*>(node)) {
        if (binary->operation == BinaryOp::Add) return "add";
        if (binary->operation == BinaryOp::Subtract) return "sub";
        if (binary->operation == BinaryOp::Multiply) return "mul";
    }
    return "unsupported";
}

const IRNode* elite_ir_callee(const IRNode* node) {
    auto* call = dynamic_cast<const IndirectCallExpr*>(node);
    return call ? &call->callee : nullptr;
}

const IRNode* elite_ir_operand(const IRNode* node, int index) {
    if (auto* construct = dynamic_cast<const ConstructExpr*>(node))
        return index >= 0 && static_cast<size_t>(index) < construct->elements.size() ? construct->elements[index] : nullptr;
    if (auto* update = dynamic_cast<const PointerUpdateExpr*>(node))
        return index == 0 ? &update->offset : nullptr;
    if (auto* deref = dynamic_cast<const DereferenceExpr*>(node))
        return index == 0 ? &deref->pointer : nullptr;
    if (auto* call = dynamic_cast<const CallExpr*>(node))
        return index >= 0 && static_cast<size_t>(index) < call->arguments.size() ? call->arguments[index] : nullptr;
    if (auto* block = dynamic_cast<const BlockExpr*>(node))
        return index == 0 ? &block->result : nullptr;
    // Keep cleanup edges out of ordinary statement order. Optional fields
    // retain their indices even when they are absent.
    if (auto* block = dynamic_cast<const BlockStmt*>(node))
        return index >= 0 && static_cast<size_t>(index) < block->statements.size() ? block->statements[index] : nullptr;
    if (auto* decl = dynamic_cast<const VariableDeclStmt*>(node)) return index == 0 ? decl->initializer : nullptr;
    if (auto* allocation = dynamic_cast<const AllocateExpr*>(node))
        return index == 0 ? allocation->initial : index == 1 && allocation->dimensions.size() == 1 ? allocation->dimensions[0] : nullptr;
    if (auto* item = dynamic_cast<const IndexExpr*>(node)) {
        if (index == 0) return &item->object;
        return index == 1 && !item->indices.empty() ? item->indices[0] : nullptr;
    }
    if (auto* release = dynamic_cast<const FreeStmt*>(node)) return index == 0 ? &release->target : nullptr;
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
        // The experimental backend interns nominal types by name in a fresh
        // LLVM context. Reject ambiguous keys before constructing any bodies.
        std::unordered_set<std::string_view> names;
        for (auto* member : program.root->members) {
            if (auto* record = dynamic_cast<const StructDecl*>(member)) {
                const auto& name = record->record.name;
                if (name.empty() || name.find('\0') != std::string::npos || !names.insert(name).second)
                    throw std::invalid_argument("Invalid or duplicate record name");
            }
        }
        std::unique_ptr<LLVMOpaqueContext, decltype(&LLVMContextDispose)> ctx(LLVMContextCreate(), LLVMContextDispose);
        std::unique_ptr<LLVMOpaqueModule, decltype(&LLVMDisposeModule)> module(
            LLVMModuleCreateWithNameInContext("bootstrap", ctx.get()), LLVMDisposeModule);
        std::unique_ptr<LLVMOpaqueBuilder, decltype(&LLVMDisposeBuilder)> builder(
            LLVMCreateBuilderInContext(ctx.get()), LLVMDisposeBuilder);
        int status = elite_lower_module(program.root, ctx.get(), module.get(), builder.get());
        if (status == 1) throw std::invalid_argument("Unsupported function signature or declaration");
        if (status == 2) throw std::invalid_argument("Duplicate function name");
        if (status == 4) throw std::invalid_argument("Unsupported record layout");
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
