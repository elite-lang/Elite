#include "ValueFlow.h"
#include "IR/Extension.h"
#include "IR/Traversal.h"

namespace Elite::Translater {
namespace {
using namespace IR;
using Binding = const VariableSymbol*;

bool carriesReferences(const Type& t) {
    switch (t.kind) {
    case TypeKind::Bool: case TypeKind::Integer: case TypeKind::Float:
    case TypeKind::Enum: case TypeKind::Void: case TypeKind::String: return false;
    default: return true;
    }
}

// A field or fixed array element is part of its root. Indirect stores and
// writes through heap handles can reach storage outside this frame.
Binding storage(const PlaceExpr& p) {
    if (auto x = dynamic_cast<const LocalRefExpr*>(&p)) return &x->variable;
    if (auto x = dynamic_cast<const ParameterRefExpr*>(&p)) return &x->variable;
    if (auto x = dynamic_cast<const FieldRefExpr*>(&p)) return storage(x->object);
    if (auto x = dynamic_cast<const IndexExpr*>(&p); x && x->object.type.kind == TypeKind::Array)
        return storage(x->object);
    return nullptr;
}

struct EscapeGraph {
    EscapeInfo info;
    std::map<Binding, BindingSet> sources;

    // Flow-insensitive inclusion constraints. A later reassignment cannot
    // retract a previously escaped address.
    void connect(Binding destination, const Expr& value) {
        if (!carriesReferences(value.type)) return;
        auto& incoming = destination ? sources[destination] : info.escapes;
        walk(value, [&](const IRNode& node) {
            if (auto p = dynamic_cast<const PlaceExpr*>(&node); p && carriesReferences(p->type))
                if (auto root = storage(*p)) incoming.insert(root);
            if (auto a = dynamic_cast<const AddressOfExpr*>(&node))
                if (auto root = storage(a->place)) incoming.insert(root);
            if (auto a = dynamic_cast<const BorrowExpr*>(&node))
                if (auto root = storage(a->place)) incoming.insert(root);
        });
    }

    void collect(const IRNode& n) {
        if (auto x = dynamic_cast<const ReturnStmt*>(&n)) {
            if (x->result) connect(nullptr, *x->result);
        } else if (auto x = dynamic_cast<const VariableDeclStmt*>(&n)) {
            if (x->initializer) connect(&x->variable, *x->initializer);
        } else if (auto x = dynamic_cast<const LetExpr*>(&n)) connect(&x->variable, x->initializer);
        else if (auto x = dynamic_cast<const AssignExpr*>(&n)) connect(storage(x->target), x->value);
        else if (auto x = dynamic_cast<const CallExpr*>(&n)) {
            for (auto arg : x->arguments) connect(nullptr, *arg);
        } else if (auto x = dynamic_cast<const GenericCallExpr*>(&n)) {
            for (auto arg : x->arguments) connect(nullptr, *arg);
        } else if (auto x = dynamic_cast<const ExtensionExpr*>(&n)) {
            for (auto arg : x->operands) connect(nullptr, *arg);
        }
    }

    EscapeInfo solve(const BlockStmt& body, const VariableGraph& graph) {
        for (auto& p : graph.points)
            if (p.kind == VariableGraph::Kind::Address) info.addressed.insert(p.binding);
        walk(body, [&](const IRNode& n) { collect(n); });
        std::vector<Binding> work(info.escapes.begin(), info.escapes.end());
        while (!work.empty()) {
            auto v = work.back();
            work.pop_back();
            auto it = sources.find(v);
            if (it == sources.end()) continue;
            for (auto source : it->second)
                if (info.escapes.insert(source).second) work.push_back(source);
        }
        return std::move(info);
    }
};
}

ByFunction<EscapeInfo> EscapeAnalysis::operator()(ModuleAnalyses& analyses) const {
    ByFunction<EscapeInfo> results;
    const auto& graphs = analyses.get<VariableAccessAnalysis>();
    for (auto member : analyses.module().members)
        if (auto fn = dynamic_cast<const FunctionDecl*>(member); fn && fn->body)
            results.emplace(&fn->function, EscapeGraph{}.solve(*fn->body, graphs.at(&fn->function)));
    return results;
}
}
