#include "IR/ControlFlow.h"
#include "IR/DataFlow.h"
#include "IR/Traversal.h"
#include "Ownership.h"
#include <algorithm>
#include <map>

namespace Elite::Translater {
namespace {
using namespace IR;
using Binding = const VariableSymbol*;

[[noreturn]] void fail(const Origin& at, const std::string& reason) {
    throw OwnershipError(at, reason);
}

enum class Op { Read, Write, Replace, Move, Drop, Shared, Exclusive, End, Declare, Point, Exit };
struct Event {
    Op op;
    const Origin& at;
    Binding owner = nullptr;
    const IRNode* loan = nullptr;
};

// Keep access order and variable identity from typed IR. A loan key is either
// the local receiving the reference or a temporary address passed to a call.
struct Trace {
    const Ownership& metadata;
    Binding confined = nullptr;
    std::vector<Event> events;
    FlowEdges edges;
    std::set<Binding> locals;
    std::map<const IRNode*, Binding> parents;
    std::map<const IRNode*, const Origin*> starts;
    size_t cursor = 0;

    size_t point(Event event) {
        events.push_back(event);
        edges.emplace_back();
        return events.size() - 1;
    }

    void emit(Event event) {
        auto next = point(event);
        edges[cursor].push_back(next);
        cursor = next;
        if (event.op == Op::Exclusive || event.op == Op::Shared) {
            parents[event.loan] = event.owner;
            starts[event.loan] = &event.at;
        }
    }

    // Splice ordered expression events between statement CFG boundaries.
    void graph(const ControlFlow& cfg, const Origin& origin) {
        auto reachable = cfg.reachable();
        std::vector<size_t> ids;
        for (auto& vertex : cfg.vertices)
            ids.push_back(point({Op::Point, vertex.node ? vertex.node->origin : origin}));
        edges[cursor].push_back(ids[cfg.entry]);
        for (size_t i = 0; i < ids.size(); ++i) {
            auto& vertex = cfg.vertices[i];
            if (!vertex.node || !reachable[i]) continue;
            cursor = ids[i];
            if (auto e = dynamic_cast<const Expr*>(vertex.node)) expr(*e);
            else stmt(dynamic_cast<const Stmt&>(*vertex.node));
            for (auto successor : vertex.successors) edges[cursor].push_back(ids[successor]);
        }
        cursor = ids[ControlFlow::exit];
    }

    void build(const IRNode& node) {
        cursor = point({Op::Point, node.origin});
        if (auto body = dynamic_cast<const BlockStmt*>(&node)) {
            graph(ControlFlow(*body), node.origin);
            events[cursor].op = Op::Exit;
        } else {
            expr(dynamic_cast<const Expr&>(node));
            emit({Op::Exit, node.origin});
        }
    }

    void alternatives(const Expr& e, const Values& branches) {
        auto fork = cursor;
        auto join = point({Op::Point, e.origin});
        for (auto branch : branches) {
            cursor = fork;
            if (branch) expr(*branch);
            edges[cursor].push_back(join);
        }
        cursor = join;
    }

    Binding root(const PlaceExpr& p, bool dereferenced = false) {
        if (auto x = dynamic_cast<const LocalRefExpr*>(&p)) return &x->variable;
        if (auto x = dynamic_cast<const ParameterRefExpr*>(&p)) {
            if (confined == &x->variable && !dereferenced)
                fail(p.origin, "cannot prove non-escaping pointer " + confined->name);
            return &x->variable;
        }
        if (auto x = dynamic_cast<const FieldRefExpr*>(&p)) return root(x->object);
        if (auto x = dynamic_cast<const IndexExpr*>(&p)) {
            auto base = root(x->object);
            auto* view = dynamic_cast<const SliceType*>(&x->object.type);
            bool pin = view && !view->writable && base;
            if (pin) emit({Op::Shared, p.origin, base, x});
            for (auto i : x->indices) expr(*i);
            if (pin) emit({Op::End, p.origin, nullptr, x});
            return base;
        }
        if (auto x = dynamic_cast<const DereferenceExpr*>(&p)) {
            if (auto load = dynamic_cast<const LoadExpr*>(&x->pointer)) return root(load->place, true);
            expr(x->pointer);
            return nullptr;
        }
        if (auto x = dynamic_cast<const MaterializeExpr*>(&p)) {
            if (p.type.kind == TypeKind::Slice) return sliceSource(x->value);
            expr(x->value);
        }
        return nullptr;
    }

    Binding access(const PlaceExpr& p, Op op) {
        auto v = root(p);
        if (!v) return nullptr;
        if (metadata.references.contains(v) && (op == Op::Move || op == Op::Drop))
            fail(p.origin, "cannot consume reference " + v->name);
        emit({op, p.origin, v});
        return v;
    }

    bool borrow(const BorrowExpr& a, const IRNode* key, bool argument = false) {
        auto owner = root(a.place);
        // A shared temporary is materialized exactly once for a plain caller.
        if (!owner && dynamic_cast<const MaterializeExpr*>(&a.place)) return false;
        if (!owner || (!argument && metadata.references.contains(owner)))
            fail(a.origin, "a reborrow requires a call argument");
        bool mut = dynamic_cast<const PointerType&>(a.type).writable;
        emit({mut ? Op::Exclusive : Op::Shared, a.origin, owner, key});
        return true;
    }

    // Inline ranges share one loan. A named parent gets a reborrow so
    // the existing backwards lifetime pass also extends its owner's loan.
    Binding sliceSource(const ValueExpr& value) {
        if (auto x = dynamic_cast<const SliceExpr*>(&value)) {
            // Named strings may contain inline bytes. Rvalues get a hidden slot.
            if (x->object.type.kind == TypeKind::String) {
                if (auto load = dynamic_cast<const LoadExpr*>(&x->object))
                    return access(load->place, Op::Read);
                expr(x->object);
                return nullptr;
            }
            auto owner = sliceSource(x->object);
            // Bounds can call user code after the base pointer was read.
            auto* view = dynamic_cast<const SliceType*>(&x->object.type);
            bool pin = view && !view->writable && owner;
            if (pin) emit({Op::Shared, x->origin, owner, &x->object});
            if (x->lower) expr(*x->lower);
            if (x->upper) expr(*x->upper);
            if (pin) emit({Op::End, x->origin, nullptr, &x->object});
            return owner;
        }
        if (auto load = dynamic_cast<const LoadExpr*>(&value))
            if (auto owner = access(load->place, Op::Read)) return owner;
        fail(value.origin, "cannot identify array slice owner");
    }

    void expr(const Expr& e) {
        if (dynamic_cast<const TypeValueExpr*>(&e)) return;
        if (auto slice = dynamic_cast<const SliceExpr*>(&e); slice && e.type.kind == TypeKind::Slice) {
            sliceSource(*slice);
            return;
        }
        // For ordinary value operands structural order is evaluation order.
        // Accesses, calls and control flow have their own loan rules below.
        if (dynamic_cast<const TypeViewExpr*>(&e) || dynamic_cast<const GenericCallExpr*>(&e) ||
            dynamic_cast<const BoundGenericExpr*>(&e) ||
            dynamic_cast<const SliceExpr*>(&e) || dynamic_cast<const UnaryExpr*>(&e) ||
            dynamic_cast<const ConversionExpr*>(&e) || dynamic_cast<const PointerExpr*>(&e) ||
            dynamic_cast<const BinaryExpr*>(&e) || dynamic_cast<const CompareExpr*>(&e) ||
            dynamic_cast<const AllocateExpr*>(&e) ||
            dynamic_cast<const AggregateExpr*>(&e)) {
            forEachChild(e, [&](const IRNode& child) { expr(dynamic_cast<const Expr&>(child)); });
            return;
        }
        if (dynamic_cast<const ConstantExpr*>(&e) || dynamic_cast<const FunctionRefExpr*>(&e) ||
            dynamic_cast<const VoidExpr*>(&e)) return;
        if (auto x = dynamic_cast<const AddressOfExpr*>(&e)) {
            if (confined) fail(e.origin, "cannot prove non-escaping pointer " + confined->name);
            access(x->place, x->place.writable ? Op::Write : Op::Read);
            return;
        }
        if (auto x = dynamic_cast<const PointerUpdateExpr*>(&e)) {
            access(x->target, Op::Write);
            return expr(x->offset);
        }
        if (auto x = dynamic_cast<const LoadExpr*>(&e)) {
            if (metadata.implicitDrops.contains(x)) return;
            access(x->place, metadata.moves.contains(x) ? Op::Move : Op::Read);
            return;
        }
        if (auto x = dynamic_cast<const AssignExpr*>(&e)) {
            auto whole = dynamic_cast<const LocalRefExpr*>(&x->target);
            expr(x->value);
            auto target = access(x->target, whole ? Op::Replace : Op::Write);
            if (metadata.moves.contains(&x->value)) {
                auto& src = dynamic_cast<const LoadExpr&>(x->value);
                if (root(src.place) == target) fail(e.origin, "overlapping move");
                if (metadata.references.contains(target)) fail(e.origin, "cannot move into a reference");
            }
            return;
        }
        if (auto x = dynamic_cast<const PostfixExpr*>(&e)) {
            access(x->target, Op::Write);
            return;
        }
        if (auto x = dynamic_cast<const CallExpr*>(&e)) {
            if (auto call = dynamic_cast<const IndirectCallExpr*>(x)) expr(call->callee);
            std::vector<const IRNode*> args;
            for (auto arg : x->arguments) {
                if (auto address = dynamic_cast<const BorrowExpr*>(arg)) {
                    if (borrow(*address, address, true)) args.push_back(address);
                } else if (arg->type.kind == TypeKind::Slice) {
                    if (auto owner = sliceSource(*arg)) {
                        emit({Op::Shared, arg->origin, owner, arg});
                        args.push_back(arg);
                    }
                } else expr(*arg);
            }
            for (auto arg : args) {
                emit({Op::End, e.origin, nullptr, arg});
            }
            return;
        }
        if (auto x = dynamic_cast<const LetExpr*>(&e)) {
            if (auto a = dynamic_cast<const BorrowExpr*>(&x->initializer)) borrow(*a, &x->variable, true);
            else expr(x->initializer);
            return expr(x->body);
        }
        if (auto x = dynamic_cast<const BlockExpr*>(&e)) return graph(ControlFlow(*x), e.origin);
        if (auto x = dynamic_cast<const LogicalExpr*>(&e)) {
            expr(x->left);
            return alternatives(e, {&x->right, nullptr});
        }
        if (auto x = dynamic_cast<const ConditionalExpr*>(&e)) {
            expr(x->condition);
            return alternatives(e, {&x->thenValue, &x->elseValue});
        }
        if (auto x = dynamic_cast<const MatchExpr*>(&e)) {
            expr(x->subject);
            Values arms;
            for (auto& arm : x->cases) arms.push_back(&arm.body);
            return alternatives(e, arms);
        }
        fail(e.origin, "unsupported expression");
    }

    void stmt(const Stmt& s) {
        if (auto x = dynamic_cast<const VariableDeclStmt*>(&s)) {
            locals.insert(&x->variable);
            emit({Op::Declare, s.origin, &x->variable});
            if (auto a = dynamic_cast<const BorrowExpr*>(x->initializer)) borrow(*a, &x->variable);
            else if (auto view = dynamic_cast<const SliceType*>(&x->variable.type)) {
                if (!x->initializer) fail(s.origin, "slice requires an initializer");
                auto owner = sliceSource(*x->initializer);
                auto key = &x->variable;
                if (owner) emit({view->writable ? Op::Exclusive : Op::Shared, s.origin, owner, key});
            } else if (x->initializer) expr(*x->initializer);
        } else if (auto x = dynamic_cast<const ExprStmt*>(&s)) expr(x->expression);
        else if (auto x = dynamic_cast<const FreeStmt*>(&s)) {
            if (auto load = dynamic_cast<const LoadExpr*>(&x->target)) access(load->place, Op::Drop);
            else expr(x->target);
        } else if (auto x = dynamic_cast<const ReturnStmt*>(&s)) {
            if (x->result) expr(*x->result);
        } else if (auto x = dynamic_cast<const IfStmt*>(&s)) {
            expr(x->condition);
        } else if (auto x = dynamic_cast<const WhileStmt*>(&s)) expr(x->condition);
        else if (auto x = dynamic_cast<const SwitchStmt*>(&s)) expr(x->subject);
        else if (!dynamic_cast<const CleanupStmt*>(&s) && !dynamic_cast<const JumpStmt*>(&s) &&
                 !dynamic_cast<const BlockStmt*>(&s) && !dynamic_cast<const LoopStmt*>(&s))
            fail(s.origin, "unsupported statement");
    }
};

using Live = std::set<const IRNode*>;
struct Loan {
    Binding owner;
    int slot;
    bool operator==(const Loan&) const = default;
};
struct State {
    std::map<Binding, int> owners;
    std::map<const IRNode*, Loan> loans;
    bool operator==(const State&) const = default;
};

struct Analysis {
    const Trace& trace;
    const Ownership::Rule& rule;

    Live before(size_t i, Live live) const {
        auto& e = trace.events[i];
        if (e.op == Op::Declare) {
            live.erase(e.owner);
            return live;
        }
        if (e.loan && e.op != Op::End) live.erase(e.loan);
        // A subview or call reborrow keeps its complete parent chain alive.
        auto key = e.op == Op::End ? e.loan : e.owner;
        while (key && trace.parents.contains(key)) {
            live.insert(key);
            key = trace.parents.at(key);
        }
        return live;
    }

    void apply(State& state, const Origin& at, Binding owner, const char* name, int arg = -1) const {
        auto& value = state.owners[owner];
        value = rule(name, value, arg);
        if (value >= 0) return;
        static const std::map<int, std::string> reasons{
            {-1, "use after move"}, {-2, "use after delete"}, {-3, "conflicting borrow"},
            {-4, "too many simultaneous loans"}, {-5, "duplicate loan"},
            {-6, "expired loan"}, {-7, "write through shared reference"},
            {-8, "inconsistent ownership across paths"}
        };
        auto reason = reasons.contains(value) ? reasons.at(value) : "rejected access";
        auto message = reason + " for " + owner->name;
        for (auto [key, loan] : state.loans) {
            if (loan.owner != owner) continue;
            const auto& start = *trace.starts.at(key);
            message += ", borrowed at " + std::to_string(start.line) + ":" + std::to_string(start.column);
            OwnershipError error(at, message);
            error.borrow = start;
            throw error;
        }
        fail(at, message);
    }

    State transfer(size_t i, State result) const {
        auto& event = trace.events[i];
        auto v = event.owner;
        auto& states = result.owners;
        auto& active = result.loans;
        auto apply = [&](Binding owner, const char* name, int arg = -1) {
            this->apply(result, event.at, owner, name, arg);
        };
        switch (event.op) {
        case Op::Declare: states[v] = 0; break;
        case Op::Point:
        case Op::Exit: break;
        case Op::Shared:
        case Op::Exclusive: {
            int slot = 0;
            while (std::ranges::any_of(active, [&](auto& item) {
                return item.second.owner == v && item.second.slot == slot;
            })) ++slot;
            apply(v, event.op == Op::Shared ? "borrowShared" : "borrowMut", slot);
            active.emplace(event.loan, Loan{v, slot});
            break;
        }
        case Op::Read:
        case Op::Write:
        case Op::Replace:
            if (auto it = active.find(v); it != active.end()) {
                // A reference can itself have outstanding argument loans.
                if (states.contains(v)) apply(v, event.op == Op::Read ? "ownerRead" : "ownerWrite");
                auto [owner, slot] = it->second;
                apply(owner, event.op == Op::Read ? "pointerRead" : "pointerWrite", slot);
            } else apply(v, event.op == Op::Read ? "ownerRead" :
                            event.op == Op::Write ? "ownerWrite" : "replaceOwner");
            break;
        case Op::Move: apply(v, "moveOut"); break;
        case Op::Drop: apply(v, "dropOwner"); break;
        case Op::End: break;
        }
        return result;
    }

    State join(size_t i, State a, const State& b) const {
        auto& at = trace.events[i].at;
        if (a.loans != b.loans) fail(at, "inconsistent loans across paths");
        // A local declared in just one arm is out of scope at the merge.
        std::erase_if(a.owners, [&](const auto& entry) {
            return trace.locals.contains(entry.first) && !b.owners.contains(entry.first);
        });
        for (auto [v, value] : b.owners)
            if (!trace.locals.contains(v)) a.owners.try_emplace(v, 0);
        for (auto [v, value] : a.owners)
            apply(a, at, v, "joinOwner", b.owners.contains(v) ? b.owners.at(v) : 0);
        return a;
    }

    void run(bool viewsOnly = false) const {
        auto live = solveFlow(trace.edges, 0, Direction::Backward, Live{},
            [&](size_t i, const Live& out) { return before(i, out); },
            [](size_t, Live a, const Live& b) { a.insert(b.begin(), b.end()); return a; });
        for (size_t i = 0; i < live.size(); ++i)
            if (live[i]) live[i] = before(i, *live[i]);

        if (viewsOnly) {
            // Even without an ownership policy, a live subview pins every
            // parent along its reborrow chain until the last use.
            for (size_t i = 0; i < live.size(); ++i) {
                const auto& e = trace.events[i];
                if (!live[i] || (e.op != Op::Replace && e.op != Op::Write &&
                                 e.op != Op::Move && e.op != Op::Drop)) continue;
                for (auto key : *live[i]) {
                    if (trace.parents.at(key) != e.owner) continue;
                    OwnershipError error(e.at, "conflicting borrow for " + e.owner->name);
                    error.borrow = *trace.starts.at(key);
                    throw error;
                }
            }
            return;
        }
        solveFlow(trace.edges, 0, Direction::Forward, State{},
            [&](size_t i, const State& in) { return transfer(i, in); },
            [&](size_t i, const State& a, const State& b) { return join(i, a, b); },
            [&](size_t from, size_t to, State state) {
                // End a loan on the specific outgoing edge where it stops being live.
                for (auto it = state.loans.begin(); it != state.loans.end();) {
                    if (live[to]->contains(it->first)) { ++it; continue; }
                    auto [owner, slot] = it->second;
                    apply(state, trace.events[from].at, owner, "endBorrow", slot);
                    it = state.loans.erase(it);
                }
                // Independent returns have no shared continuation.
                return trace.events[to].op == Op::Exit ? State{} : state;
            });
    }
};
}

void Ownership::checkViews(const IRNode& node) const {
    bool views = false;
    walk(node, [&](const IRNode& child) {
        if (auto slice = dynamic_cast<const SliceExpr*>(&child))
            if (slice->object.type.kind == TypeKind::String) views = true;
    });
    if (!views) return;
    Trace trace{*this};
    trace.build(node);
    Analysis{trace, {}}.run(true);
}

void Ownership::verifyPointer(const IR::BlockStmt& body, const IR::ParameterSymbol& param) const {
    Trace{*this, &param}.build(body);
}

void Ownership::check(const IR::IRNode& node, const Rule& rule) const {
    Trace trace{*this};
    trace.build(node);
    Analysis{trace, rule}.run();
}
}
