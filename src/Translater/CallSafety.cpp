#include "FunctionDomain.h"
#include "SafetyQueries.h"
#include "Diagnostic.h"
#include "IR/Extension.h"
#include "IR/Traversal.h"
#include <algorithm>
#include <deque>

namespace Elite::Translater::Safety {
using namespace IR;

bool FunctionSet::subset(const FunctionSet& domain) const {
    return std::ranges::all_of(members, [&](Function f) { return domain.contains(f); });
}
FunctionSet FunctionSet::operator|(const FunctionSet& other) const {
    auto result = *this;
    result.members.insert(other.begin(), other.end());
    return result;
}
FunctionSet FunctionSet::operator&(const FunctionSet& other) const {
    FunctionSet result;
    for (auto f : members) if (other.contains(f)) result.members.insert(f);
    return result;
}
FunctionSet FunctionSet::operator-(const FunctionSet& other) const {
    FunctionSet result;
    for (auto f : members) if (!other.contains(f)) result.members.insert(f);
    return result;
}

Verdict disjoint(const Region& a, const Region& b) {
    auto le = [](Bound x, Bound y) {
        if (x.constant && y.constant) return *x.constant <= *y.constant;
        return !x.constant && !y.constant && x.symbol && x.symbol == y.symbol;
    };
    for (auto r : {a, b})
        if (r.first.constant && r.last.constant && *r.first.constant > *r.last.constant)
            return Verdict::Unknown;
    if (le(a.last, a.first) || le(b.last, b.first)) return Verdict::Proven;
    if (!a.root || !b.root || a.storage != b.storage) return Verdict::Unknown;
    if (a.root != b.root)
        return a.storage == Storage::Direct ? Verdict::Proven : Verdict::Unknown;
    if (a.fields != b.fields) {
        // A record and its field can overlap. Only different siblings
        // within an inline record have independent storage.
        if (a.storage != Storage::Direct) return Verdict::Unknown;
        auto [left, right] = std::ranges::mismatch(a.fields, b.fields);
        return left != a.fields.end() && right != b.fields.end() ? Verdict::Proven : Verdict::Unknown;
    }
    if (le(a.last, b.first) || le(b.last, a.first)) return Verdict::Proven;
    if (a.first.constant && a.last.constant && b.first.constant && b.last.constant)
        return Verdict::Conflict;
    return Verdict::Unknown;
}

namespace {
// Restrict symbolic cancellation to loads of immutable formals. In particular,
// two identical-looking field loads can straddle a mutation in an argument.
Binding immutableParameter(const ValueExpr* expr) {
    auto load = dynamic_cast<const LoadExpr*>(expr);
    auto param = load ? dynamic_cast<const ParameterRefExpr*>(&load->place) : nullptr;
    return param && !param->variable.writable ? &param->variable : nullptr;
}
}

Verdict disjoint(const ValueExpr& a, const ValueExpr& b) {
    return Regions{}.alias(a, b);
}

namespace {
Binding root(const Expr& e) {
    if (auto p = dynamic_cast<const ParameterRefExpr*>(&e)) return &p->variable;
    if (auto p = dynamic_cast<const LocalRefExpr*>(&e)) return &p->variable;
    if (auto p = dynamic_cast<const GlobalRefExpr*>(&e)) return &p->variable;
    if (auto p = dynamic_cast<const FieldRefExpr*>(&e)) return root(p->object);
    if (auto p = dynamic_cast<const IndexExpr*>(&e)) return root(p->object);
    if (auto p = dynamic_cast<const SliceExpr*>(&e)) return root(p->object);
    if (auto p = dynamic_cast<const DereferenceExpr*>(&e)) return root(p->pointer);
    if (auto p = dynamic_cast<const LoadExpr*>(&e)) return root(p->place);
    if (auto p = dynamic_cast<const BorrowExpr*>(&e)) return root(p->place);
    if (auto p = dynamic_cast<const AddressOfExpr*>(&e)) return root(p->place);
    if (auto p = dynamic_cast<const MoveExpr*>(&e)) return root(p->place);
    if (auto p = dynamic_cast<const CopyExpr*>(&e)) return root(p->place);
    return nullptr;
}

bool mayAlias(const ValueExpr& value) {
    switch (value.type.kind) {
    case TypeKind::Void: case TypeKind::Bool: case TypeKind::Integer:
    case TypeKind::Float: case TypeKind::Enum: return false;
    default: return true;
    }
}

struct Edge {
    Function target;
    Values actuals;
    bool returned = false;
};
struct Body {
    const FunctionDecl* decl;
    Summary direct;
    std::vector<Edge> edges;
    std::set<Function> users;
};

void scan(Body& body, std::span<const Contract> contracts) {
    auto& s = body.direct;
    if (!body.decl->body) {
        s.unknown = true;
        return;
    }
    std::set<const DirectCallExpr*> returned;
    walk(*body.decl->body, [&](const IRNode& n) {
        if (auto c = dynamic_cast<const DirectCallExpr*>(&n)) {
            body.edges.push_back({&c->function, c->arguments, returned.contains(c)});
        } else if (auto c = dynamic_cast<const GenericCallExpr*>(&n)) {
            Values args{&c->descriptor};
            args.insert(args.end(), c->arguments.begin(), c->arguments.end());
            body.edges.push_back({&c->function, std::move(args)});
        } else if (auto c = dynamic_cast<const IndirectCallExpr*>(&n)) {
            if (auto ref = dynamic_cast<const FunctionRefExpr*>(&c->callee))
                body.edges.push_back({&ref->function, c->arguments});
            else if (auto arg = dynamic_cast<const ParameterSymbol*>(root(c->callee));
                     arg && !arg->writable && arg->type.kind == TypeKind::Function) {
                // The membership check at every call site bounds the possible
                // targets. Keep a symbolic callback for open domains.
                for (auto& rule : contracts) {
                    if (rule.kind != Contract::Member || rule.forbidden.inverted || !rule.forbidden.bound.empty() ||
                        !rule.targets.finite.contains(&body.decl->function) ||
                        body.decl->parameters.at(rule.first) != arg) continue;
                    for (auto target : rule.forbidden.finite)
                        if (target->signature.parameters == static_cast<const FunctionType&>(arg->type).parameters)
                            body.edges.push_back({target, c->arguments});
                    return;
                }
                Callback callback{arg, {}};
                for (auto v : c->arguments) callback.arguments.push_back(root(*v));
                s.callbacks.insert(std::move(callback));
            }
            else s.unknown = true;
        } else if (dynamic_cast<const VirtualCallExpr*>(&n) || dynamic_cast<const ExtensionExpr*>(&n)) {
            s.unknown = true;
        } else if (auto r = dynamic_cast<const LoadExpr*>(&n)) {
            s.effects.insert({Effect::Read, root(r->place)});
        } else if (auto a = dynamic_cast<const AssignExpr*>(&n)) {
            auto dst = root(a->target);
            s.effects.insert({Effect::Write, dst});
            if (mayAlias(a->value) && !dynamic_cast<const LocalRefExpr*>(&a->target))
                s.effects.insert({Effect::Escape, root(a->value)});
        } else if (auto p = dynamic_cast<const PostfixExpr*>(&n)) {
            s.effects.insert({Effect::Read, root(p->target)});
            s.effects.insert({Effect::Write, root(p->target)});
        } else if (auto p = dynamic_cast<const PointerUpdateExpr*>(&n)) {
            s.effects.insert({Effect::Read, root(p->target)});
            s.effects.insert({Effect::Write, root(p->target)});
        } else if (auto f = dynamic_cast<const FreeStmt*>(&n)) {
            s.effects.insert({Effect::Release, root(f->target)});
        } else if (auto r = dynamic_cast<const ReturnStmt*>(&n); r && r->result && mayAlias(*r->result)) {
            // Preorder visits the return before its operand. Only expose
            // callee return aliases if the wrapper actually returns the value.
            if (auto call = dynamic_cast<const DirectCallExpr*>(r->result)) returned.insert(call);
            else s.effects.insert({Effect::ReturnAlias, root(*r->result)});
        }
    });
    for (const auto& edge : body.edges) {
        Invocation call{edge.target, {}};
        for (auto arg : edge.actuals) call.arguments.push_back(root(*arg));
        s.calls.insert(std::move(call));
    }
}

// A summary may refer only to its own formals and globals after crossing
// a call boundary. Do not conflate local variables in distinct invocations.
template<class Resolve>
void propagate(Summary& out, const FunctionDecl& callee, const Summary& in,
               const std::vector<Binding>& args, Resolve resolve, bool returned = false) {
    auto replace = [&](Binding b) -> Binding {
        auto it = std::ranges::find(callee.parameters, b);
        if (it == callee.parameters.end()) return dynamic_cast<const GlobalSymbol*>(b);
        return args.at(it - callee.parameters.begin());
    };
    out.unknown |= in.unknown;
    for (auto effect : in.effects) {
        if (returned || effect.kind != Effect::ReturnAlias)
            out.effects.insert({effect.kind, replace(effect.root)});
    }
    for (auto call : in.calls) {
        for (auto& arg : call.arguments) arg = replace(arg);
        out.calls.insert(std::move(call));
    }
    for (auto cb : in.callbacks) {
        for (auto& arg : cb.arguments) arg = replace(arg);
        auto it = std::ranges::find(callee.parameters, cb.formal);
        if (it == callee.parameters.end()) out.unknown = true;
        else resolve(it - callee.parameters.begin(), std::move(cb.arguments));
    }
}
}

static Results analyzeImpl(std::span<const Module* const> modules, size_t limit, std::span<const Contract> contracts) {
    Results result;
    std::map<Function, Body> bodies;
    std::deque<Function> queue;
    std::set<Function> pending;
    for (auto m : modules) for (auto d : m->members) {
        auto fn = dynamic_cast<const FunctionDecl*>(d);
        if (!fn) continue;
        auto f = &fn->function;
        auto& body = bodies[f];
        if (body.decl && body.decl->body && fn->body && body.decl != fn)
            throw std::invalid_argument("Duplicate function definition");
        if (!body.decl || fn->body) body.decl = fn;
    }
    for (auto& [f, body] : bodies) {
        scan(body, contracts);
        for (auto& e : body.edges) {
            if (auto it = bodies.find(e.target); it != bodies.end())
                it->second.users.insert(f);
            else body.direct.unknown = true;
            for (auto arg : e.actuals)
                if (auto ref = dynamic_cast<const FunctionRefExpr*>(arg))
                    if (auto target = bodies.find(&ref->function); target != bodies.end())
                        target->second.users.insert(f);
        }
        result.functions[f] = body.direct;
    }
    // Iterative postorder: a long acyclic chain needs one pass, independent
    // of allocation order. Cycles are handled by the change queue below.
    for (const auto& [start, unused] : bodies) {
        if (!pending.insert(start).second) continue;
        std::vector<std::pair<Function, size_t>> stack{{start, 0}};
        while (!stack.empty()) {
            auto& [f, index] = stack.back();
            const auto& edges = bodies.at(f).edges;
            if (index == edges.size()) {
                queue.push_back(f);
                stack.pop_back();
            } else {
                auto target = edges[index++].target;
                if (bodies.contains(target) && pending.insert(target).second)
                    stack.emplace_back(target, 0);
            }
        }
    }
    // Revisit just the callers whose inputs changed. Saturated summaries
    // become opaque rather than silently dropping a possibly conflicting call.
    std::set<Function> saturated;
    while (!queue.empty()) {
        auto f = queue.front();
        queue.pop_front();
        pending.erase(f);
        if (saturated.contains(f)) continue;
        ++result.evaluations;
        auto& body = bodies.at(f);
        auto& out = result.functions.at(f);
        auto next = body.direct;
        for (auto& e : body.edges) {
            auto it = bodies.find(e.target);
            if (it == bodies.end()) continue;
            std::vector<Binding> args;
            for (auto v : e.actuals) args.push_back(root(*v));
            auto resolve = [&](size_t slot, std::vector<Binding> bindings) {
                auto value = e.actuals.at(slot);
                if (auto ref = dynamic_cast<const FunctionRefExpr*>(value)) {
                    next.calls.insert({&ref->function, bindings});
                    auto target = bodies.find(&ref->function);
                    if (target == bodies.end()) next.unknown = true;
                    else propagate(next, *target->second.decl, result.functions.at(&ref->function),
                                   bindings, [&](size_t, auto) { next.unknown = true; });
                } else if (auto p = dynamic_cast<const ParameterSymbol*>(root(*value));
                           p && !p->writable && p->type.kind == TypeKind::Function) {
                    next.callbacks.insert({p, std::move(bindings)});
                } else next.unknown = true;
            };
            propagate(next, *it->second.decl, result.functions.at(e.target), args, resolve, e.returned);
            if (next.calls.size() + next.effects.size() + next.callbacks.size() > limit) break;
        }
        if (next.calls.size() + next.effects.size() + next.callbacks.size() > limit) {
            next = {};
            next.unknown = true;
            saturated.insert(f);
        }
        if (next == out) continue;
        out = std::move(next);
        for (auto caller : body.users)
            if (pending.insert(caller).second) queue.push_back(caller);
    }
    return result;
}

Results analyze(std::span<const Module* const> modules, size_t limit) {
    return analyzeImpl(modules, limit, {});
}

Results CallAnalysis::operator()(const Module& m) const {
    const Module* modules[] = {&m};
    return analyze(modules);
}

void Constraints::add(Rule rule) {
    for (auto f : rule.active)
        if (!f || rule.protectedSlot >= f->signature.parameters.size())
            throw std::invalid_argument("Missing protected resource parameter");
    for (auto f : rule.forbidden)
        if (!f || rule.modifiedSlot >= f->signature.parameters.size())
            throw std::invalid_argument("Missing modified resource parameter");
    for (auto& prior : rules)
        if (prior.active == rule.active && prior.protectedSlot == rule.protectedSlot &&
            prior.modifiedSlot == rule.modifiedSlot) {
            prior.forbidden = prior.forbidden | rule.forbidden;
            return;
        }
    rules.push_back(std::move(rule));
}

Verdict Constraints::check(const FunctionDecl& fn, const Results& results) const {
    Verdict answer = Verdict::Proven;
    for (const auto& rule : rules) {
        if (!rule.active.contains(&fn.function) || rule.forbidden.empty()) continue;
        auto& summary = results.functions.at(&fn.function);
        if (summary.unknown || !summary.callbacks.empty()) answer = Verdict::Unknown;
        for (auto& call : summary.calls) {
            if (!rule.forbidden.contains(call.target)) continue;
            if (call.arguments.at(rule.modifiedSlot) == fn.parameters.at(rule.protectedSlot))
                return Verdict::Conflict;
            answer = Verdict::Unknown;
        }
    }
    return answer;
}

void Constraints::verify(const FunctionDecl& fn, const Results& results) const {
    auto verdict = check(fn, results);
    if (verdict == Verdict::Proven) return;
    throw std::invalid_argument(fn.function.name + (verdict == Verdict::Conflict
        ? ": forbidden nested call on protected storage" : ": cannot prove nested call safety"));
}

namespace {
// Only facts about immutable parameters survive intervening calls. A comparison
// made in one branch must never justify a call in the other branch.
using Guards = std::vector<std::pair<Binding, Binding>>;
bool guarded(const ValueExpr& a, const ValueExpr& b, const Guards& guards) {
    auto x = dynamic_cast<const SliceExpr*>(&a);
    auto y = dynamic_cast<const SliceExpr*>(&b);
    if (!x || !y || !immutableParameter(&x->object) ||
        immutableParameter(&x->object) != immutableParameter(&y->object)) return false;
    for (auto [lo, hi] : guards)
        if ((immutableParameter(x->upper) == lo && immutableParameter(y->lower) == hi) ||
            (immutableParameter(y->upper) == lo && immutableParameter(x->lower) == hi)) return true;
    return false;
}

void visitGuarded(const IRNode& node, Guards& guards,
                  const std::function<void(const IRNode&)>& visit) {
    visit(node);
    if (auto branch = dynamic_cast<const IfStmt*>(&node)) {
        visitGuarded(branch->condition, guards, visit);
        auto saved = guards.size();
        if (auto cmp = dynamic_cast<const CompareExpr*>(&branch->condition)) {
            auto l = immutableParameter(&cmp->left), r = immutableParameter(&cmp->right);
            if (l && r && (cmp->operation == CompareOp::Less || cmp->operation == CompareOp::LessEqual))
                guards.emplace_back(l, r);
        }
        visitGuarded(branch->thenBranch, guards, visit);
        guards.resize(saved);
        if (branch->elseBranch) visitGuarded(*branch->elseBranch, guards, visit);
        return;
    }
    forEachChild(node, [&](const IRNode& child) { visitGuarded(child, guards, visit); });
}
// Infer slice and callback obligations only through private wrappers. Public signatures
// need an explicit contract because their callers may be compiled separately.
using Pair = std::pair<size_t, size_t>;
using Obligations = std::map<Function, std::set<Pair>>;
using Memberships = std::map<Function, std::map<size_t, Domain>>;

// Every use of a forwarded callback must accept it. The domain can only
// shrink, so cycles converge even when the same slot has several consumers.
bool narrow(Memberships& domains, Function f, size_t slot, const Domain& allowed) {
    auto [it, inserted] = domains[f].try_emplace(slot, allowed);
    if (inserted) return true;
    auto common = it->second & allowed;
    if (common == it->second) return false;
    it->second = std::move(common);
    return true;
}

void inferForwarding(std::span<const Module* const> modules, Obligations& required, Memberships& domains) {
    if (required.empty() && domains.empty()) return;
    struct Use {
        const FunctionDecl* caller;
        const DirectCallExpr* call;
    };
    std::map<Function, std::vector<Use>> uses;
    for (auto m : modules) for (auto d : m->members) {
        auto fn = dynamic_cast<const FunctionDecl*>(d);
        if (!fn || fn->isPublic || !fn->body) continue;
        walk(*fn->body, [&](const IRNode& node) {
            if (auto call = dynamic_cast<const DirectCallExpr*>(&node))
                uses[&call->function].push_back({fn, call});
        });
    }
    std::deque<Function> queue;
    std::set<Function> pending;
    auto enqueue = [&](Function f) {
        if (pending.insert(f).second) queue.push_back(f);
    };
    for (auto& [fn, pairs] : required) enqueue(fn);
    for (auto& [fn, slots] : domains) enqueue(fn);
    while (!queue.empty()) {
        auto target = queue.front();
        queue.pop_front();
        pending.erase(target);
        for (auto [fn, call] : uses[target]) {
            auto& params = fn->parameters;
            auto index = [&](size_t i) -> size_t {
                auto arg = immutableParameter(call->arguments.at(i));
                return std::ranges::find(params, arg) - params.begin();
            };
            if (auto pairs = required.find(target); pairs != required.end()) {
                for (auto [left, right] : pairs->second) {
                    auto a = index(left), b = index(right);
                    if (a == b || a == params.size() || b == params.size()) continue;
                    if (required[&fn->function].insert(std::minmax(a, b)).second)
                        enqueue(&fn->function);
                }
            }
            if (auto slots = domains.find(target); slots != domains.end()) {
                for (auto& [slot, allowed] : slots->second) {
                    auto i = index(slot);
                    if (i != params.size() && narrow(domains, &fn->function, i, allowed))
                        enqueue(&fn->function);
                }
            }
        }
    }
}

}

void verifyContracts(std::span<const Module* const> modules, std::span<const Contract> contracts) {
    if (contracts.empty()) return;
    Constraints rules;
    Memberships domains;
    Obligations required;
    bool nested = false;
    for (auto& contract : contracts) {
        if (!contract.targets.bound.empty() || (contract.kind != Contract::Member && !contract.forbidden.bound.empty()))
            throw std::invalid_argument("Effect rules cannot distinguish erased generic instances");
        if (contract.targets.inverted || (contract.kind == Contract::During && contract.forbidden.inverted))
            throw std::invalid_argument("Call constraint requires a finite domain");
        if (contract.kind == Contract::During) {
            rules.add({contract.targets.finite, contract.forbidden.finite});
            nested = true;
        } else {
            if (contract.kind == Contract::Member) {
                for (auto f : contract.targets.finite)
                    narrow(domains, f, contract.first, contract.forbidden);
                continue;
            }
            for (auto f : contract.targets.finite) {
                auto& params = f->signature.parameters;
                auto [a, b] = std::minmax(contract.first, contract.second);
                if (a == b || b >= params.size() || params[a]->kind != TypeKind::Slice ||
                    params[b]->kind != TypeKind::Slice)
                    throw std::invalid_argument("Disjoint constraint needs two distinct slice parameters");
                required[f].emplace(a, b);
            }
        }
    }
    inferForwarding(modules, required, domains);
    auto restricted = [&](Function f) { return required.contains(f) || domains.contains(f); };
    std::vector<Contract> members;
    if (nested) for (auto& [fn, slots] : domains)
        for (auto& [slot, allowed] : slots)
            members.push_back({Contract::Member, {{fn}}, allowed, slot});
    auto facts = nested ? analyzeImpl(modules, 4096, members) : Results{};
    for (auto m : modules) {
        ModuleAnalyses snapshot(*m);
        Queries regions(snapshot);
        for (auto d : m->members) {
            auto fn = dynamic_cast<const FunctionDecl*>(d);
            if (!fn) continue;
            if (nested) {
                try { rules.verify(*fn, facts); }
                catch (const std::invalid_argument& error) { throw LocatedError(*fn, error.what()); }
            }
            if (!fn->body || (required.empty() && domains.empty())) continue;
            Guards guards;
            visitGuarded(*fn->body, guards, [&](const IRNode& node) {
                if (auto ref = dynamic_cast<const FunctionRefExpr*>(&node); ref && restricted(&ref->function))
                    throw LocatedError(node, "Cannot erase call precondition through a function reference");
                auto call = dynamic_cast<const DirectCallExpr*>(&node);
                if (!call || !restricted(&call->function)) return;
                if (auto slots = domains.find(&call->function); slots != domains.end()) {
                    for (auto& [slot, allowed] : slots->second) {
                        auto arg = call->arguments.at(slot);
                        if (auto ref = dynamic_cast<const FunctionRefExpr*>(arg)) {
                            if (allowed.finite.contains(&ref->function) != allowed.inverted) continue;
                        } else if (auto bound = dynamic_cast<const BoundGenericExpr*>(arg)) {
                            auto tag = dynamic_cast<const TypeValueExpr*>(&bound->descriptor);
                            if (tag && allowed.bound.contains({&bound->function, &tag->represented}) != allowed.inverted)
                                continue;
                        } else if (auto param = immutableParameter(arg)) {
                            auto outer = domains.find(&fn->function);
                            if (outer != domains.end()) {
                                auto index = std::ranges::find(fn->parameters, param) - fn->parameters.begin();
                                auto actual = outer->second.find(index);
                                if (actual != outer->second.end() && (actual->second - allowed).empty()) continue;
                            }
                        }
                        throw LocatedError(node, call->function.name + ": cannot prove callback membership");
                    }
                }
                auto obligations = required.find(&call->function);
                if (obligations == required.end()) return;
                for (auto [first, second] : obligations->second) {
                    auto& arg = *call->arguments.at(first);
                    auto& other = *call->arguments.at(second);
                    auto v = regions.alias(arg, other);
                    if (v == Verdict::Unknown && guarded(arg, other, guards)) continue;
                    if (v == Verdict::Unknown) {
                        // A wrapper can forward a declared precondition, including
                        // after reordering parameters. All its callers must prove it.
                        auto x = immutableParameter(&arg), y = immutableParameter(&other);
                        auto outer = required.find(&fn->function);
                        if (outer != required.end()) for (auto [i, j] : outer->second) {
                            auto a = fn->parameters.at(i), b = fn->parameters.at(j);
                            if ((x == a && y == b) || (x == b && y == a)) v = Verdict::Proven;
                        }
                    }
                    if (v != Verdict::Proven)
                        throw LocatedError(node, call->function.name + (v == Verdict::Conflict
                            ? ": overlapping slices" : ": cannot prove disjoint slices"));
                }
            });
        }
    }
}
}
