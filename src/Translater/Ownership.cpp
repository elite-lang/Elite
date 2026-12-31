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

enum class Op { Read, Write, Replace, Move, Drop, Shared, Exclusive, End, Forget, Fork, Else, Join };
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
    std::map<const IRNode*, size_t> last;
    std::map<const IRNode*, size_t> created;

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
            for (auto i : x->indices) expr(*i);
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
        if (created.contains(v)) last[v] = events.size();
        events.push_back({op, p.origin, v});
        return v;
    }

    bool borrow(const BorrowExpr& a, const IRNode* key, bool argument = false) {
        auto owner = root(a.place);
        // A shared temporary is materialized exactly once for a plain caller.
        if (!owner && dynamic_cast<const MaterializeExpr*>(&a.place)) return false;
        if (!owner || (!argument && metadata.references.contains(owner)))
            fail(a.origin, "a reborrow requires a call argument");
        if (created.contains(owner)) last[owner] = events.size();
        bool mut = dynamic_cast<const PointerType&>(a.type).writable;
        created[key] = last[key] = events.size();
        events.push_back({mut ? Op::Exclusive : Op::Shared, a.origin, owner, key});
        return true;
    }

    // Inline ranges share one loan. A named parent gets a reborrow so
    // the existing backwards lifetime pass also extends its owner's loan.
    Binding sliceSource(const ValueExpr& value) {
        if (auto x = dynamic_cast<const SliceExpr*>(&value)) {
            auto owner = sliceSource(x->object);
            if (x->lower) expr(*x->lower);
            if (x->upper) expr(*x->upper);
            return owner;
        }
        if (auto load = dynamic_cast<const LoadExpr*>(&value))
            if (auto owner = access(load->place, Op::Read)) return owner;
        fail(value.origin, "cannot identify array slice owner");
    }

    void expr(const Expr& e) {
        if (auto x = dynamic_cast<const SliceExpr*>(&e)) {
            expr(x->object);
            if (x->lower) expr(*x->lower);
            if (x->upper) expr(*x->upper);
            return;
        }
        if (dynamic_cast<const ConstantExpr*>(&e) || dynamic_cast<const FunctionRefExpr*>(&e)) return;
        if (auto x = dynamic_cast<const AddressOfExpr*>(&e)) {
            if (confined) fail(e.origin, "cannot prove non-escaping pointer " + confined->name);
            access(x->place, x->place.writable ? Op::Write : Op::Read);
            return;
        }
        if (auto x = dynamic_cast<const PointerExpr*>(&e)) { expr(x->left); return expr(x->right); }
        if (auto x = dynamic_cast<const PointerUpdateExpr*>(&e)) {
            access(x->target, Op::Write);
            return expr(x->offset);
        }
        if (auto x = dynamic_cast<const LoadExpr*>(&e)) {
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
        if (auto x = dynamic_cast<const UnaryExpr*>(&e)) return expr(x->operand);
        if (auto x = dynamic_cast<const ConversionExpr*>(&e)) return expr(x->operand);
        if (auto x = dynamic_cast<const BinaryExpr*>(&e)) { expr(x->left); return expr(x->right); }
        if (auto x = dynamic_cast<const CompareExpr*>(&e)) { expr(x->left); return expr(x->right); }
        if (auto x = dynamic_cast<const LogicalExpr*>(&e)) { expr(x->left); return expr(x->right); }
        if (auto x = dynamic_cast<const AllocateExpr*>(&e)) {
            if (x->initial) expr(*x->initial);
            for (auto dim : x->dimensions) expr(*dim);
            return;
        }
        if (auto x = dynamic_cast<const AggregateExpr*>(&e)) {
            for (auto element : x->elements) expr(*element);
            return;
        }
        if (auto x = dynamic_cast<const CallExpr*>(&e)) {
            if (auto call = dynamic_cast<const IndirectCallExpr*>(x)) expr(call->callee);
            std::vector<const BorrowExpr*> args;
            for (auto arg : x->arguments) {
                if (auto address = dynamic_cast<const BorrowExpr*>(arg)) {
                    if (borrow(*address, address, true)) args.push_back(address);
                } else expr(*arg);
            }
            for (auto arg : args) {
                last[arg] = events.size();
                events.push_back({Op::End, e.origin});
            }
            return;
        }
        if (auto x = dynamic_cast<const LetExpr*>(&e)) {
            if (auto a = dynamic_cast<const BorrowExpr*>(&x->initializer)) borrow(*a, &x->variable, true);
            else expr(x->initializer);
            return expr(x->body);
        }
        if (auto x = dynamic_cast<const BlockExpr*>(&e)) { stmt(x->body); return expr(x->result); }
        if (auto x = dynamic_cast<const MatchExpr*>(&e)) {
            expr(x->subject);
            for (auto& arm : x->cases) expr(arm.body);
            return;
        }
        fail(e.origin, "unsupported expression");
    }

    // Keep outside loans used on a conditional path live through the merge.
    // Loops must preserve their entry state, including on the zero-trip path.
    void paths(const Stmt& s, const Stmt& yes, const Stmt* no, const Expr* step = nullptr,
               const Expr* repeatedCondition = nullptr) {
        auto start = events.size();
        events.push_back({Op::Fork, s.origin});
        if (repeatedCondition) expr(*repeatedCondition);
        stmt(yes);
        if (step) expr(*step);
        events.push_back({Op::Else, s.origin});
        if (no) stmt(*no);
        for (auto& [key, end] : last)
            if (created.at(key) < start && end >= start) end = events.size();
        events.push_back({Op::Join, s.origin});
    }

    void stmt(const Stmt& s) {
        if (auto x = dynamic_cast<const BlockStmt*>(&s)) {
            for (auto item : x->statements) stmt(*item);
            for (auto cleanup : x->onFallthrough) stmt(cleanup->action);
            for (auto item : x->statements)
                if (auto decl = dynamic_cast<const VariableDeclStmt*>(item))
                    events.push_back({Op::Forget, decl->origin, &decl->variable});
        } else if (auto x = dynamic_cast<const VariableDeclStmt*>(&s)) {
            if (auto a = dynamic_cast<const BorrowExpr*>(x->initializer)) borrow(*a, &x->variable);
            else if (auto view = dynamic_cast<const SliceType*>(&x->variable.type)) {
                auto owner = sliceSource(*x->initializer);
                auto key = &x->variable;
                created[key] = last[key] = events.size();
                events.push_back({view->writable ? Op::Exclusive : Op::Shared, s.origin, owner, key});
            } else if (x->initializer) expr(*x->initializer);
        } else if (auto x = dynamic_cast<const ExprStmt*>(&s)) expr(x->expression);
        else if (auto x = dynamic_cast<const FreeStmt*>(&s)) {
            if (auto load = dynamic_cast<const LoadExpr*>(&x->target)) access(load->place, Op::Drop);
            else expr(x->target);
        } else if (auto x = dynamic_cast<const ReturnStmt*>(&s)) {
            if (x->result) expr(*x->result);
        } else if (auto x = dynamic_cast<const IfStmt*>(&s)) {
            expr(x->condition);
            paths(s, x->thenBranch, x->elseBranch);
        } else if (auto x = dynamic_cast<const WhileStmt*>(&s)) {
            auto loop = dynamic_cast<const ForStmt*>(x);
            if (loop) stmt(loop->init);
            paths(s, x->body, nullptr, loop ? &loop->step : nullptr, &x->condition);
        } else if (auto x = dynamic_cast<const SwitchStmt*>(&s)) {
            expr(x->subject);
            for (auto& arm : x->cases) paths(s, arm.body, nullptr);
        } else if (!dynamic_cast<const CleanupStmt*>(&s) && !dynamic_cast<const JumpStmt*>(&s))
            fail(s.origin, "unsupported statement");
    }
};
}

void Ownership::verifyPointer(const IR::BlockStmt& body, const IR::ParameterSymbol& param) const {
    Trace trace{*this, &param};
    trace.stmt(body);
}

void Ownership::check(const IR::IRNode& node, const Rule& rule) const {
    Trace trace{*this};
    if (auto body = dynamic_cast<const IR::BlockStmt*>(&node)) trace.stmt(*body);
    else trace.expr(dynamic_cast<const IR::Expr&>(node));
    // Keep the parent alive until a call-scoped reborrow ends, including
    // named arguments lowered into temporaries before the call.
    for (auto it = trace.events.rbegin(); it != trace.events.rend(); ++it) {
        if (it->loan && trace.created.contains(it->owner)) {
            auto& end = trace.last.at(it->owner);
            end = std::max(end, trace.last.at(it->loan));
        }
    }
    using States = std::map<Binding, int>;
    States states;
    struct Branch { States before, yes; };
    std::vector<Branch> stack;
    struct Loan { Binding owner; int slot; };
    std::map<const IRNode*, Loan> active;
    std::multimap<size_t, const IRNode*> endings;
    for (auto [key, end] : trace.last) endings.emplace(end, key);
    for (size_t i = 0; i < trace.events.size(); ++i) {
        auto& event = trace.events[i];
        auto v = event.owner;
        auto apply = [&](Binding owner, const char* name, int arg = -1) {
            auto& state = states[owner];
            state = rule(name, state, arg);
            if (state >= 0) return;
            static const std::map<int, std::string> reasons{
                {-1, "use after move"}, {-2, "use after delete"}, {-3, "conflicting borrow"},
                {-4, "too many simultaneous loans"}, {-5, "duplicate loan"},
                {-6, "expired loan"}, {-7, "write through shared reference"},
                {-8, "inconsistent ownership across paths"}
            };
            auto reason = reasons.contains(state) ? reasons.at(state) : "rejected access";
            auto message = reason + " for " + owner->name;
            for (auto [key, loan] : active) {
                if (loan.owner != owner) continue;
                const auto& start = trace.events.at(trace.created.at(key)).at;
                message += ", borrowed at " + std::to_string(start.line) + ":" + std::to_string(start.column);
                break;
            }
            fail(event.at, message);
        };
        switch (event.op) {
        case Op::Forget: states.erase(v); break;
        case Op::Fork: stack.push_back({states, {}}); break;
        case Op::Else:
            stack.back().yes = std::move(states);
            states = stack.back().before;
            break;
        case Op::Join:
            for (auto [owner, state] : stack.back().yes) states.try_emplace(owner, 0);
            for (auto [owner, state] : states) apply(owner, "joinOwner", stack.back().yes[owner]);
            stack.pop_back();
            break;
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
        auto [first, end] = endings.equal_range(i);
        for (auto it = first; it != end; ++it) {
            auto [owner, slot] = active.at(it->second);
            apply(owner, "endBorrow", slot);
            active.erase(it->second);
        }
    }
}
}
