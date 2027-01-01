#include "DefiniteAssignment.h"
#include "IR/ControlFlow.h"
#include "IR/DataFlow.h"
#include "IR/Traversal.h"
#include <algorithm>

namespace Elite::Translater {
namespace {
using namespace IR;

// Sparse product of fields and constant array indices. A complete subtree
// needs no children, even for a very large fixed-size array.
struct Step { uint64_t index, count; };
using Path = std::vector<Step>;
struct Parts {
    bool full = false;
    std::map<uint64_t, Parts> children;
    bool operator==(const Parts&) const = default;

    void write(const Path& path, size_t depth = 0) {
        if (full) return;
        if (depth < path.size()) {
            auto [index, count] = path[depth];
            children[index].write(path, depth + 1);
            if (children.size() != count ||
                !std::ranges::all_of(children, [](auto& child) { return child.second.full; })) return;
        }
        full = true;
        children.clear();
    }

    bool covers(const Path& path) const {
        auto node = this;
        for (auto step : path) {
            if (node->full) return true;
            auto it = node->children.find(step.index);
            if (it == node->children.end()) return false;
            node = &it->second;
        }
        return node->full;
    }

    void intersect(const Parts& other) {
        if (other.full) return;
        if (full) { *this = other; return; }
        for (auto it = children.begin(); it != children.end();) {
            auto found = other.children.find(it->first);
            if (found == other.children.end()) it = children.erase(it);
            else {
                it->second.intersect(found->second);
                ++it;
            }
        }
    }
};

struct State {
    // A missing entry means the entire binding is available.
    std::map<const LocalSymbol*, Parts> partial;
    bool interpreted = false;
    bool fallsThrough = true;
    bool operator==(const State&) const = default;
};

State join(size_t, State a, const State& b) {
    a.fallsThrough |= b.fallsThrough;
    for (auto& [local, parts] : b.partial) {
        auto [it, fresh] = a.partial.emplace(local, parts);
        if (!fresh) it->second.intersect(parts);
    }
    return a;
}

[[noreturn]] void fail(const IRNode& site, const std::string& message) {
    auto& at = site.origin;
    throw std::invalid_argument(std::to_string(at.line) + ":" + std::to_string(at.column) + ": " + message);
}

std::optional<State> analyze(const ControlFlow&, State);

struct Transfer {
    State state;

    // Evaluate address operands before the RHS. A dynamic index cannot
    // establish any particular element and requires a fully initialized base.
    const LocalSymbol* locate(const PlaceExpr& p, Path& path, bool& dynamic) {
        if (auto local = dynamic_cast<const LocalRefExpr*>(&p)) return &local->variable;
        if (auto field = dynamic_cast<const FieldRefExpr*>(&p)) {
            auto root = locate(field->object, path, dynamic);
            if (root && !dynamic) {
                const auto& type = static_cast<const StructType&>(field->object.type);
                auto& fields = type.context.definition(type.symbol).fields;
                auto i = std::ranges::find(fields, &field->field);
                path.push_back({static_cast<uint64_t>(i - fields.begin()), fields.size()});
            }
            return root;
        }
        if (auto item = dynamic_cast<const IndexExpr*>(&p)) {
            auto array = dynamic_cast<const ArrayType*>(&item->object.type);
            if (!array) {
                expr(item->object);
                for (auto index : item->indices) expr(*index);
                return nullptr;
            }
            auto root = locate(item->object, path, dynamic);
            uint64_t flat = 0;
            size_t axis = 0;
            for (auto index : item->indices) {
                expr(*index);
                auto n = dynamic_cast<const IntegerConstant*>(index);
                if (!n) dynamic = true;
                if (!dynamic) flat = flat * array->shape[axis] + uint64_t(n->value);
                ++axis;
            }
            if (!dynamic) path.push_back({flat, array->length});
            return root;
        }
        forEachChild(p, [&](const IRNode& child) { expr(child); });
        return nullptr;
    }

    void expr(const IRNode& node) {
        if (auto a = dynamic_cast<const AssignExpr*>(&node)) {
            Path path;
            bool dynamic = false;
            auto root = locate(a->target, path, dynamic);
            expr(a->value);
            auto it = state.partial.find(root);
            if (!dynamic && it != state.partial.end()) {
                it->second.write(path);
                if (it->second.full) state.partial.erase(it);
            }
        } else if (auto p = dynamic_cast<const PlaceExpr*>(&node)) {
            Path path;
            bool dynamic = false;
            auto root = locate(*p, path, dynamic);
            auto it = state.partial.find(root);
            if (it != state.partial.end() && !it->second.covers(path))
                fail(node, "possibly uninitialized read of " + root->name);
        } else if (auto block = dynamic_cast<const BlockExpr*>(&node)) {
            auto output = analyze(ControlFlow(*block), state);
            if (output) state = std::move(*output);
        } else if (auto logical = dynamic_cast<const LogicalExpr*>(&node)) {
            expr(logical->left);
            auto left = dynamic_cast<const BoolConstant*>(&logical->left);
            if (left && left->value != (logical->operation == LogicalOp::And)) return;
            auto skipped = state;
            expr(logical->right);
            if (!left) state = join(0, std::move(skipped), state);
        } else if (auto cond = dynamic_cast<const ConditionalExpr*>(&node)) {
            expr(cond->condition);
            Transfer other{state};
            expr(cond->thenValue);
            other.expr(cond->elseValue);
            state = join(0, std::move(other.state), state);
        } else if (auto match = dynamic_cast<const MatchExpr*>(&node)) {
            expr(match->subject);
            std::optional<State> result;
            for (auto& arm : match->cases) {
                Transfer branch{state};
                branch.expr(arm.body);
                result = result ? join(0, std::move(*result), branch.state) : std::move(branch.state);
            }
            if (result) state = std::move(*result);
        } else forEachChild(node, [&](const IRNode& child) { expr(child); });
    }

    void visit(const IRNode& node) {
        // Control bodies, loop steps and exit cleanups have their own vertices.
        if (auto x = dynamic_cast<const VariableDeclStmt*>(&node)) {
            if (x->initializer) expr(*x->initializer);
            auto record = dynamic_cast<const StructType*>(&x->variable.type);
            // VariableFlow handles scalars in emitted modules. Interpreter-only
            // bodies never enter that pipeline, so also track their scalars.
            if (!state.interpreted && !record && !dynamic_cast<const ArrayType*>(&x->variable.type)) return;
            if (!x->initializer && !(record && record->context.definition(record->symbol).isUnion))
                state.partial[&x->variable] = {};
        } else if (auto x = dynamic_cast<const ReturnStmt*>(&node)) {
            if (x->result) expr(*x->result);
            state.fallsThrough = false;
        } else if (auto x = dynamic_cast<const IfStmt*>(&node)) expr(x->condition);
        else if (auto x = dynamic_cast<const WhileStmt*>(&node)) expr(x->condition);
        else if (auto x = dynamic_cast<const SwitchStmt*>(&node)) expr(x->subject);
        else if (dynamic_cast<const Expr*>(&node) || dynamic_cast<const ExprStmt*>(&node) ||
                 dynamic_cast<const FreeStmt*>(&node)) expr(node);
    }
};

std::optional<State> analyze(const ControlFlow& graph, State seed) {
    FlowEdges edges;
    for (auto& v : graph.vertices) {
        edges.push_back(v.successors);
        // Preserve the structural CFG for other passes. Only propagate
        // facts along the executable edge of a literal condition.
        const ValueExpr* condition = nullptr;
        bool invert = false;
        if (auto branch = dynamic_cast<const IfStmt*>(v.node)) condition = &branch->condition;
        if (auto loop = dynamic_cast<const WhileStmt*>(v.node)) {
            condition = &loop->condition;
            invert = loop->test == WhileStmt::Test::DoUntil;
        }
        if (auto literal = dynamic_cast<const BoolConstant*>(condition))
            edges.back() = {v.successors.at(literal->value != invert ? 0 : 1)};
    }
    auto facts = solveFlow(edges, graph.entry, Direction::Forward, std::move(seed),
        [&](size_t i, const State& in) {
            Transfer transfer{in};
            if (auto node = graph.vertices[i].node) transfer.visit(*node);
            return std::move(transfer.state);
        }, join);
    return std::move(facts[ControlFlow::exit]);
}

void checkFunction(const FunctionDecl& fn, const ControlFlow& graph, bool interpreted = false) {
    auto exit = analyze(graph, State{{}, interpreted});
    if (exit && exit->fallsThrough && fn.function.signature.result.kind != TypeKind::Void)
        fail(fn, "missing return in " + fn.function.name);
}
}

void checkInterpretedBody(const IR::FunctionDecl& fn) {
    if (fn.body) checkFunction(fn, IR::ControlFlow(*fn.body), true);
}

void checkFunctionFlow(ModuleAnalyses& analyses) {
    auto& graphs = analyses.get<IR::ControlFlowAnalysis>();
    for (auto member : analyses.module().members) {
        auto fn = dynamic_cast<const IR::FunctionDecl*>(member);
        if (!fn || !fn->body) continue;
        checkFunction(*fn, graphs.at(&fn->function));
    }
}
}
