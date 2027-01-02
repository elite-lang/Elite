#include "ResourceChecks.h"
#include "Diagnostic.h"
#include "IR/ControlFlow.h"
#include "IR/DataFlow.h"
#include "IR/Traversal.h"
#include <algorithm>

namespace Elite::Translater::Safety {
using namespace IR;
namespace {
using Roots = std::set<Binding>;
bool handle(const Type& type) {
    return type.kind == TypeKind::Pointer || type.kind == TypeKind::HeapArray;
}

// Keep the count binding and its destination together across CFG joins. A
// result from another read cannot justify access to this buffer.
struct Outcome {
    Binding count = nullptr;
    int64_t result = 0;
    uint64_t prefix = 0;
    auto operator<=>(const Outcome&) const = default;
};
struct State {
    bool feasible = true;
    Roots owed, released, moved;
    std::map<Binding, std::set<Outcome>> buffers;
    bool operator==(const State&) const = default;
};

State join(size_t, State a, const State& b) {
    if (!a.feasible) return b;
    if (!b.feasible) return a;
    a.owed.insert(b.owed.begin(), b.owed.end());
    a.released.insert(b.released.begin(), b.released.end());
    a.moved.insert(b.moved.begin(), b.moved.end());
    for (auto& [buffer, outcomes] : b.buffers)
        a.buffers[buffer].insert(outcomes.begin(), outcomes.end());
    return a;
}

bool matches(CompareOp op, int64_t x, int64_t y) {
    switch (op) {
    case CompareOp::Equal: return x == y;
    case CompareOp::NotEqual: return x != y;
    case CompareOp::Less: return x < y;
    case CompareOp::LessEqual: return x <= y;
    case CompareOp::Greater: return x > y;
    case CompareOp::GreaterEqual: return x >= y;
    }
    throw std::logic_error("Unknown comparison");
}

// A may-release summary alone cannot discharge a cleanup obligation. Only
// accept a straight-line disposer with a single unconditional free.
bool disposer(const FunctionDecl& fn, Binding param) {
    if (!fn.body || !fn.body->onFallthrough.empty()) return false;
    auto& items = fn.body->statements;
    if (items.empty() || items.size() > 2) return false;
    auto drop = dynamic_cast<const FreeStmt*>(items.front());
    if (!drop || root(drop->target) != param || !dynamic_cast<const LoadExpr*>(&drop->target)) return false;
    if (items.size() == 1) return true;
    auto ret = dynamic_cast<const ReturnStmt*>(items.back());
    return ret && ret->onExit.empty() && (!ret->result || dynamic_cast<const ConstantExpr*>(ret->result));
}

struct Checker {
    const Results& facts;
    const Declarations& decls;
    bool ownership, reads;
    std::map<Binding, Binding> aliases;
    Roots stack, allocated, unstable;
    std::map<const DirectCallExpr*, Binding> counts;

    Binding resolve(Binding b) const {
        auto it = aliases.find(b);
        return it == aliases.end() ? b : it->second;
    }

    Binding actual(const DirectCallExpr& call, Binding formal) const {
        auto& params = decls.at(&call.function)->parameters;
        auto pos = std::ranges::find(params, formal);
        return pos == params.end() ? nullptr : resolve(root(*call.arguments.at(pos - params.begin())));
    }

    void collect(const IRNode& n) {
        // Expressions are atomic CFG vertices. Never treat a call on only
        // one short-circuit arm as an unconditional write or release.
        if (dynamic_cast<const ConditionalExpr*>(&n) || dynamic_cast<const LogicalExpr*>(&n) ||
            dynamic_cast<const MatchExpr*>(&n)) {
            walk(n, [](const IRNode& child) {
                if (dynamic_cast<const CallExpr*>(&child) || dynamic_cast<const FreeStmt*>(&child) ||
                    dynamic_cast<const MoveExpr*>(&child))
                    throw LocatedError(child, "Cannot prove conditional resource effects");
            });
        }
        if (auto a = dynamic_cast<const AssignExpr*>(&n)) {
            if (auto local = dynamic_cast<const LocalRefExpr*>(&a->target)) {
                unstable.insert(&local->variable);
                if (handle(local->type)) throw LocatedError(n, "Cannot track reassigned resource handle");
            }
        }
        if (auto p = dynamic_cast<const PostfixExpr*>(&n)) unstable.insert(root(p->target));
        if (auto p = dynamic_cast<const AddressOfExpr*>(&n)) {
            auto source = root(p->place);
            unstable.insert(source);
            // A returned alias can refer straight to &local, with no
            // intermediate pointer declaration in the caller.
            if (dynamic_cast<const LocalSymbol*>(source) || dynamic_cast<const ParameterSymbol*>(source))
                stack.insert(source);
            if (handle(p->place.type)) throw LocatedError(n, "Cannot track address-taken resource handle");
        }
        if (auto p = dynamic_cast<const BorrowExpr*>(&n)) unstable.insert(root(p->place));
        auto var = dynamic_cast<const VariableDeclStmt*>(&n);
        if (!var || !var->initializer) return;
        auto b = &var->variable;
        auto value = var->initializer;
        auto call = dynamic_cast<const DirectCallExpr*>(value);
        if (call && value->type.kind == TypeKind::Integer) counts.emplace(call, b);
        if (!handle(value->type)) return;
        if (dynamic_cast<const AllocateExpr*>(value)) allocated.insert(b);
        else if (auto addr = dynamic_cast<const AddressOfExpr*>(value)) {
            if (!dynamic_cast<const LocalRefExpr*>(&addr->place))
                throw LocatedError(n, "Cannot prove address lifetime");
            aliases[b] = root(addr->place);
        } else if (call) {
            auto found = facts.functions.find(&call->function);
            if (found == facts.functions.end() || found->second.unknown)
                throw LocatedError(n, "Cannot prove returned pointer lifetime");
            Roots sources;
            for (auto& e : found->second.effects)
                if (e.kind == Effect::ReturnAlias) sources.insert(actual(*call, e.root));
            if (sources.size() != 1 || !*sources.begin())
                throw LocatedError(n, "Cannot prove returned pointer lifetime");
            aliases[b] = *sources.begin();
        } else if (auto src = root(*value)) aliases[b] = resolve(src);
        else throw LocatedError(n, "Cannot prove resource origin");
    }

    void release(State& state, Binding b, const IRNode& site) const {
        if (!b || stack.contains(b)) throw LocatedError(site, "Invalid release of borrowed storage");
        if (!state.released.insert(b).second) throw LocatedError(site, "Double release of " + b->name);
        state.owed.erase(b);
    }

    void checkCall(State& state, const DirectCallExpr& call) const {
        auto it = facts.functions.find(&call.function);
        if (it == facts.functions.end() || it->second.unknown || !it->second.callbacks.empty()) {
            if (std::ranges::any_of(call.arguments, [](auto v) { return handle(v->type); }))
                throw LocatedError(call, "Unknown resource effects");
            return;
        }
        auto& summary = it->second;
        if (ownership) for (auto& effect : summary.effects) {
            if (effect.kind != Effect::Escape && effect.kind != Effect::Release &&
                effect.kind != Effect::Consume) continue;
            auto b = actual(call, effect.root);
            if (!b) throw LocatedError(call, "Unknown resource effect target");
            if (effect.kind == Effect::Escape) throw LocatedError(call, "Pointer escape through " + call.function.name);
            if (effect.kind != Effect::Release || !disposer(*decls.at(&call.function), effect.root))
                throw LocatedError(call, "Cannot prove unconditional resource transfer");
            release(state, b, call);
        }
        if (!reads) return;
        auto count = counts.find(&call);
        for (auto& [buffer, options] : state.buffers) {
            auto& params = decls.at(&call.function)->parameters;
            bool passed = false;
            std::set<Outcome> next;
            for (auto p : params) {
                if (p->type.kind != TypeKind::HeapArray || actual(call, p) != buffer) continue;
                passed = true;
                for (auto& [result, written] : summary.initialized) {
                    Binding c = count == counts.end() || unstable.contains(count->second) ? nullptr : count->second;
                    next.insert({c, result, summary.initializedPrefix(p, result)});
                }
            }
            if (passed) options = next.empty() ? std::set<Outcome>{{}} : std::move(next);
        }
    }

    State transfer(const ControlFlow::Vertex& vertex, State state) const {
        auto node = evaluation(vertex.node);
        if (!node || !state.feasible) return state;
        auto var = dynamic_cast<const VariableDeclStmt*>(node);
        auto drop = dynamic_cast<const FreeStmt*>(node);
        if (drop) {
            auto load = dynamic_cast<const LoadExpr*>(&drop->target);
            if (!load || (!dynamic_cast<const LocalRefExpr*>(&load->place) &&
                          !dynamic_cast<const ParameterRefExpr*>(&load->place)))
                throw LocatedError(*node, "Cannot prove release target");
            auto b = root(drop->target);
            if (state.moved.contains(b)) throw LocatedError(*node, "Release after move");
            if (ownership) release(state, resolve(b), *node);
            state.buffers.erase(resolve(b));
            return state;
        }
        walk(*node, [&](const IRNode& n) {
            if (auto call = dynamic_cast<const DirectCallExpr*>(&n)) checkCall(state, *call);
            else if (dynamic_cast<const CallExpr*>(&n) || dynamic_cast<const GenericCallExpr*>(&n))
                throw LocatedError(n, "Unknown indirect resource effects");
            if (auto load = dynamic_cast<const LoadExpr*>(&n); load && reads) {
                auto index = dynamic_cast<const IndexExpr*>(&load->place);
                if (index && index->object.type.kind == TypeKind::HeapArray) {
                    auto b = resolve(root(index->object));
                    auto it = state.buffers.find(b);
                    auto offset = index->indices.size() == 1 ?
                        dynamic_cast<const IntegerConstant*>(index->indices.front()) : nullptr;
                    if (!offset || offset->value < 0 || it == state.buffers.end() ||
                        std::ranges::any_of(it->second, [&](auto o) { return uint64_t(offset->value) >= o.prefix; }))
                        throw LocatedError(n, "Read outside proven initialized prefix");
                }
            }
            if (!ownership) return;
            if (dynamic_cast<const AllocateExpr*>(&n) && (!var || var->initializer != &n))
                throw LocatedError(n, "Bind allocation to a local to track cleanup");
            if (auto ref = dynamic_cast<const LocalRefExpr*>(&n); ref && handle(ref->type)) {
                auto b = &ref->variable;
                if (state.moved.contains(b)) throw LocatedError(n, "Use after move of " + b->name);
                if (state.released.contains(resolve(b))) throw LocatedError(n, "Use after release of " + b->name);
            }
            if (auto ref = dynamic_cast<const ParameterRefExpr*>(&n); ref && state.released.contains(&ref->variable))
                throw LocatedError(n, "Use after release of " + ref->variable.name);
            if (auto move = dynamic_cast<const MoveExpr*>(&n); move && handle(move->type))
                state.moved.insert(root(move->place));
            if (auto store = dynamic_cast<const AssignExpr*>(&n); store && handle(store->value.type))
                throw LocatedError(n, "Pointer escape through store");
        }, WalkOrder::PostOrder);
        // Only a complete store statement extends the definite prefix.
        // Embedded or conditional assignments cannot establish this fact.
        if (reads) {
            auto stmt = dynamic_cast<const ExprStmt*>(node);
            auto assign = stmt ? dynamic_cast<const AssignExpr*>(&stmt->expression) : nullptr;
            auto index = assign ? dynamic_cast<const IndexExpr*>(&assign->target) : nullptr;
            if (index && index->object.type.kind == TypeKind::HeapArray && index->indices.size() == 1) {
                auto offset = dynamic_cast<const IntegerConstant*>(index->indices.front());
                auto it = state.buffers.find(resolve(root(index->object)));
                if (offset && offset->value >= 0 && it != state.buffers.end()) {
                    std::set<Outcome> written;
                    for (auto o : it->second) {
                        if (o.prefix == uint64_t(offset->value)) ++o.prefix;
                        written.insert(o);
                    }
                    it->second = std::move(written);
                }
            }
        }
        if (var) {
            auto b = &var->variable;
            state.moved.erase(b);
            if (allocated.contains(b)) {
                if (ownership && !state.owed.insert(b).second)
                    throw LocatedError(*node, "Missing cleanup before reallocation");
                state.released.erase(b);
                if (reads && b->type.kind == TypeKind::HeapArray) state.buffers[b] = {Outcome{}};
            }
        }
        auto ret = dynamic_cast<const ReturnStmt*>(vertex.node);
        if (ownership && ret && ret->result && handle(ret->result->type)) {
            auto b = resolve(root(*ret->result));
            if (!b || stack.contains(b) || dynamic_cast<const AddressOfExpr*>(ret->result))
                throw LocatedError(*ret, "Dangling or unknown returned pointer");
            state.owed.erase(b);
            state.released.insert(b); // a deferred delete would invalidate the return
        }
        return state;
    }
};
}

void verifyResources(const FunctionDecl& fn, const Results& facts, const Declarations& decls,
                     bool ownership, bool reads) {
    Checker check{facts, decls, ownership, reads};
    walk(*fn.body, [&](const IRNode& n) { check.collect(n); });
    ControlFlow cfg(*fn.body);
    if (cfg.vertices.size() > 4096) throw LocatedError(fn, "Resource analysis budget exceeded");
    FlowEdges edges;
    for (auto& v : cfg.vertices) edges.push_back(v.successors);
    State initial;
    if (reads) for (auto p : fn.parameters)
        if (p->type.kind == TypeKind::HeapArray) initial.buffers[p] = {Outcome{}};
    auto incoming = solveFlow(edges, cfg.entry, Direction::Forward, initial,
        [&](size_t i, State s) { return check.transfer(cfg.vertices[i], std::move(s)); }, join,
        [&](size_t i, size_t next, State s) {
            auto branch = dynamic_cast<const IfStmt*>(cfg.vertices[i].node);
            if (!reads || !branch || edges[i][0] == edges[i][1]) return s;
            auto cmp = dynamic_cast<const CompareExpr*>(&branch->condition);
            if (!cmp || !dynamic_cast<const LoadExpr*>(&cmp->left)) return s;
            auto count = root(cmp->left);
            auto limit = dynamic_cast<const IntegerConstant*>(&cmp->right);
            auto integer = dynamic_cast<const IntegerType*>(&cmp->left.type);
            if (!count || !limit || !integer || !integer->isSigned) return s;
            for (auto& [buffer, options] : s.buffers) {
                std::erase_if(options, [&](Outcome o) {
                    return o.count == count && matches(cmp->operation, o.result, limit->value) != (next == edges[i][0]);
                });
                if (options.empty()) s.feasible = false;
            }
            return s;
        });
    auto& exit = incoming[ControlFlow::exit];
    if (exit && exit->feasible && !exit->owed.empty())
        throw LocatedError(fn, "Missing cleanup on exit for " + (*exit->owed.begin())->name);
}
}
