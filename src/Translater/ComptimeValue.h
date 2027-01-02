#pragma once

#include "AST/EliteNodes.h"
#include "IR/IRBuilder.h"
#include <map>
#include <functional>
#include <memory>
#include <variant>

namespace Elite::Translater {
class Translation;
struct Generation;

namespace CT {
// An arena-borrowed, immutable handle. Distinct from a residual value.
struct Node {
    const IR::IRNode* value;
    // Keep lookup in the inspected module even inside an imported generator.
    std::function<const IR::FunctionDecl&(const IR::FunctionSymbol&)> resolve = {};
};

struct IRFrame;
struct FunctionBuilder {
    const IR::LambdaScope* scope;
    const IR::Type* result;
    IR::Parameters parameters;
    struct Region {
        const IR::ValueExpr* condition;
        const IR::LabelSymbol* loop;
        IR::Statements outer;
    };
    std::vector<Region> regions;
    IR::Statements statements;
    bool runtimeOnly = false;
    const IR::FunctionDecl* completed = nullptr;
};
using BuilderRef = std::shared_ptr<FunctionBuilder>;

using FrameRef = std::shared_ptr<IRFrame>;

struct Syntax {
    AST::Syntax fragment;
    std::shared_ptr<Translation> environment;
    const IR::ValueExpr* literal = nullptr;
    std::string parentKind, parentField;
    std::shared_ptr<const Generation> generation;
};
struct Field {
    std::string name;
    const IR::Type* type;
    const IR::StructType* record = nullptr;
    size_t index = 0;
    bool writable = true;
};

struct Fields {
    const IR::StructType* record = nullptr;
    // Copies share an append-only tail but each sees only its own prefix.
    std::shared_ptr<std::vector<Field>> tail;
    size_t count = 0;
    size_t baseSize() const {
        return record ? record->context.definition(record->symbol).fields.size() : 0;
    }
    size_t size() const { return baseSize() + count; }
    Field at(size_t i) const {
        auto base = baseSize();
        if (i < base) {
            auto f = record->context.definition(record->symbol).fields[i];
            return {f->name, &f->type, record, i, f->writable};
        }
        if (i - base >= count) throw std::invalid_argument("Field index out of bounds");
        return tail->at(i - base);
    }
};

struct TypeDomain;
using Domain = std::shared_ptr<const TypeDomain>;
struct ConstraintValue { std::function<bool(const IR::Type&)> matches; };
using ConstraintList = std::vector<ConstraintValue>;
struct Aggregate;
using Storage = std::shared_ptr<Aggregate>;
// Scalar IR constants preserve their declared widths at translation boundaries.
// The interpreter uses native scalars while evaluating arithmetic.
using Value = std::variant<std::monostate, int64_t, double, bool, std::string,
                           const IR::Type*, Syntax, const IR::FunctionSymbol*,
                           Fields, Field, Node, FrameRef, BuilderRef, Storage, const IR::ValueExpr*, ConstraintValue, ConstraintList, Domain>;

// A binding owns a value, including the permission to rebind it. Copies
// made by quote retain the old value even after the original is assigned.
struct Local {
    Value value;
    bool writable;
    Local(Value initial, bool mut = false) : value(std::move(initial)), writable(mut) {}
};

// A frame is shared by statement helpers within one interpreted invocation.
struct IRFrame {
    const IR::FunctionDecl* function = nullptr;
    // Untyped node buffer. The Elite evaluator owns its layout and lookup policy.
    std::vector<Node> nodes;
    // Native evaluation stores typed values. The reflection API binds
    // immutable expression handles through the same lexical slot table.
    std::map<const IR::VariableSymbol*, Local> slots;
    std::vector<const IR::VariableSymbol*> declarations;
    // Incomplete aggregates never become IR expressions. Each entry holds
    // only initialized children of one parent, keyed by its resolved path.
    using Path = std::vector<size_t>;
    using Parts = std::map<size_t, const IR::ValueExpr*>;
    std::map<const IR::VariableSymbol*, std::map<Path, Parts>> partial;
    IR::Values elements; // Temporary frame for left-to-right aggregate construction.
};

struct Aggregate {
    std::vector<Value> items;
    // Only metadata records have an AST identity and a field-name table.
    AST::NodeRef record;
    std::map<std::string, size_t> fields;
    const IR::Type* runtimeType = nullptr;
    // A closure snapshot owns evaluated captures, never evaluator frame addresses.
    const IR::ClosureExpr* closure = nullptr;
};

Value& writableElement(Storage&, size_t index, unsigned& budget);
}
}
