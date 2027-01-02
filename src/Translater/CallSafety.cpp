#include "FunctionDomain.h"
#include "SafetyQueries.h"
#include "Diagnostic.h"
#include "IR/Extension.h"
#include "IR/Traversal.h"
#include <algorithm>
#include <deque>
#include <ranges>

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
    const IRNode* site;
    bool returned;
};
struct Body {
    const FunctionDecl* decl = nullptr;
    Summary direct;
    std::vector<Edge> edges;
    std::set<Function> users;
    std::vector<Function> dependencies;
    std::map<Binding, Values> definitions;
    std::set<Binding> addressed;
    std::map<const ValueExpr*, std::set<Function>> choices;
    std::map<Binding, const ValueExpr*> initializers;
    std::set<Binding> changed;

    // Only follow unchanged local loads. Reassigned or address-taken slots
    // need flow-sensitive reaching definitions, not their first initializer.
    const ValueExpr* source(const ValueExpr* value) const {
        for (size_t depth = 0; depth < 64; ++depth) {
            auto load = dynamic_cast<const LoadExpr*>(value);
            auto local = load ? dynamic_cast<const LocalRefExpr*>(&load->place) : nullptr;
            if (!local || changed.contains(&local->variable) || addressed.contains(&local->variable)) break;
            auto def = initializers.find(&local->variable);
            if (def == initializers.end()) break;
            value = def->second;
        }
        return value;
    }

    Binding actual(const ValueExpr& value) const {
        auto v = mayAlias(value) ? source(&value) : &value;
        return root(*v);
    }
};

// Join every candidate, including assignments from other branches. A cycle,
// address escape or unsupported source leaves the call open.
bool targets(const Body& body, const ValueExpr& value, std::set<Function>& out, size_t& fuel) {
    if (!fuel) return false;
    --fuel;
    if (auto ref = dynamic_cast<const FunctionRefExpr*>(&value)) {
        out.insert(&ref->function);
        return true;
    }
    if (auto block = dynamic_cast<const BlockExpr*>(&value))
        return targets(body, block->result, out, fuel);
    if (auto c = dynamic_cast<const ConditionalExpr*>(&value)) {
        auto left = targets(body, c->thenValue, out, fuel);
        return targets(body, c->elseValue, out, fuel) && left;
    }
    auto load = dynamic_cast<const LoadExpr*>(&value);
    auto local = load ? dynamic_cast<const LocalRefExpr*>(&load->place) : nullptr;
    if (!local || body.addressed.contains(&local->variable)) return false;
    auto it = body.definitions.find(&local->variable);
    if (it == body.definitions.end()) return false;
    for (auto input : it->second)
        if (!targets(body, *input, out, fuel)) return false;
    return true;
}

Trace step(Function caller, const IRNode* site, Trace next = {}) {
    return std::make_shared<Step>(Step{caller, site, std::move(next)});
}

// Callback effects have two witnesses: the forwarding chain to the
// indirect call and the path inside the chosen callback implementation.
Trace concatenate(Trace prefix, Trace tail) {
    if (!tail) return prefix;
    std::vector<const Step*> path;
    for (auto p = prefix.get(); p; p = p->next.get()) path.push_back(p);
    for (auto p : std::views::reverse(path)) tail = step(p->caller, p->site, tail);
    return tail;
}

void scan(Body& body, std::span<const Contract> contracts) {
    auto& s = body.direct;
    if (!body.decl->body) {
        s.unknown = true;
        return;
    }
    auto caller = &body.decl->function;
    Values returns;
    walk(*body.decl->body, [&](const IRNode& n) {
        if (auto v = dynamic_cast<const VariableDeclStmt*>(&n); v && v->initializer) {
            body.initializers.emplace(&v->variable, v->initializer);
            if (v->variable.type.kind == TypeKind::Function)
                body.definitions[&v->variable].push_back(v->initializer);
        }
        if (auto a = dynamic_cast<const AssignExpr*>(&n)) {
            body.changed.insert(root(a->target));
            if (a->value.type.kind == TypeKind::Function)
                body.definitions[root(a->target)].push_back(&a->value);
        }
        if (auto p = dynamic_cast<const PointerUpdateExpr*>(&n)) body.changed.insert(root(p->target));
        if (auto p = dynamic_cast<const PostfixExpr*>(&n)) body.changed.insert(root(p->target));
        if (auto p = dynamic_cast<const MoveExpr*>(&n)) body.changed.insert(root(p->place));
        if (auto a = dynamic_cast<const AddressOfExpr*>(&n)) body.addressed.insert(root(a->place));
        if (auto a = dynamic_cast<const BorrowExpr*>(&n)) body.addressed.insert(root(a->place));
        if (auto r = dynamic_cast<const ReturnStmt*>(&n); r && r->result)
            returns.push_back(r->result);
    });
    std::set<const ValueExpr*> returned;
    for (auto value : returns) returned.insert(body.source(value));
    walk(*body.decl->body, [&](const IRNode& n) {
        if (auto c = dynamic_cast<const DirectCallExpr*>(&n)) {
            body.edges.push_back({&c->function, c->arguments, c, returned.contains(c)});
        } else if (auto c = dynamic_cast<const GenericCallExpr*>(&n)) {
            Values args{&c->descriptor};
            args.insert(args.end(), c->arguments.begin(), c->arguments.end());
            body.edges.push_back({&c->function, std::move(args), c, returned.contains(c)});
        } else if (auto c = dynamic_cast<const IndirectCallExpr*>(&n)) {
            if (auto arg = immutableParameter(body.source(&c->callee)); arg && arg->type.kind == TypeKind::Function) {
                // The membership check at every call site bounds the possible
                // targets. Keep a symbolic callback for open domains.
                for (auto& rule : contracts) {
                    if (rule.kind != Contract::Member || rule.forbidden.inverted || !rule.forbidden.bound.empty() ||
                        !rule.targets.finite.contains(&body.decl->function) ||
                        body.decl->parameters.at(rule.first) != arg) continue;
                    for (auto target : rule.forbidden.finite)
                        if (target->signature.parameters == static_cast<const FunctionType&>(arg->type).parameters)
                            body.edges.push_back({target, c->arguments, c, returned.contains(c)});
                    return;
                }
                Callback callback{arg, {}, returned.contains(c), step(caller, c)};
                for (auto v : c->arguments) callback.arguments.push_back(body.actual(*v));
                s.callbacks.insert(std::move(callback));
            } else {
                size_t fuel = 128;
                std::set<Function> choices;
                if (!targets(body, c->callee, choices, fuel)) s.unknown = true;
                for (auto f : choices) body.edges.push_back({f, c->arguments, c, returned.contains(c)});
            }
        } else if (dynamic_cast<const VirtualCallExpr*>(&n) || dynamic_cast<const ExtensionExpr*>(&n)) {
            s.unknown = true;
        } else if (auto move = dynamic_cast<const MoveExpr*>(&n)) {
            s.effects.insert({Effect::Consume, root(move->place), step(caller, &n)});
        } else if (auto ptr = dynamic_cast<const DereferenceExpr*>(&n)) {
            s.preconditions.insert(body.actual(ptr->pointer));
        } else if (auto index = dynamic_cast<const IndexExpr*>(&n)) {
            s.preconditions.insert(root(index->object));
        } else if (auto r = dynamic_cast<const LoadExpr*>(&n)) {
            s.effects.insert({Effect::Read, root(r->place), step(caller, &n)});
        } else if (auto a = dynamic_cast<const AssignExpr*>(&n)) {
            auto dst = root(a->target);
            s.effects.insert({Effect::Write, dst, step(caller, &n)});
            if (mayAlias(a->value) && !dynamic_cast<const LocalRefExpr*>(&a->target))
                s.effects.insert({Effect::Escape, body.actual(a->value), step(caller, &n)});
        } else if (auto p = dynamic_cast<const PostfixExpr*>(&n)) {
            s.effects.insert({Effect::Read, root(p->target), step(caller, &n)});
            s.effects.insert({Effect::Write, root(p->target), step(caller, &n)});
        } else if (auto p = dynamic_cast<const PointerUpdateExpr*>(&n)) {
            s.effects.insert({Effect::Read, root(p->target), step(caller, &n)});
            s.effects.insert({Effect::Write, root(p->target), step(caller, &n)});
        } else if (auto f = dynamic_cast<const FreeStmt*>(&n)) {
            auto resource = body.actual(f->target);
            s.preconditions.insert(resource);
            s.effects.insert({Effect::Release, resource, step(caller, &n)});
        } else if (auto r = dynamic_cast<const ReturnStmt*>(&n); r && r->result && mayAlias(*r->result)) {
            auto value = body.source(r->result);
            if (!dynamic_cast<const DirectCallExpr*>(value) && !dynamic_cast<const IndirectCallExpr*>(value))
                s.effects.insert({Effect::ReturnAlias, root(*value), step(caller, &n)});
        }
    });
    for (const auto& edge : body.edges) {
        Invocation call{edge.target, {}, step(caller, edge.site)};
        for (auto arg : edge.actuals) {
            if (arg->type.kind != TypeKind::Function || body.choices.contains(arg)) continue;
            size_t fuel = 128;
            std::set<Function> choices;
            if (targets(body, *arg, choices, fuel)) body.choices.emplace(arg, std::move(choices));
        }
        for (auto arg : edge.actuals) call.arguments.push_back(body.actual(*arg));
        s.calls.insert(std::move(call));
    }
}

// A summary may refer only to its own formals and globals after crossing
// a call boundary. Do not conflate local variables in distinct invocations.
template<class Resolve>
void propagate(Summary& out, const FunctionDecl& callee, const Summary& in,
               const std::vector<Binding>& args, Trace prefix, Resolve resolve, bool returned) {
    auto replace = [&](Binding b) -> Binding {
        auto it = std::ranges::find(callee.parameters, b);
        if (it == callee.parameters.end()) return dynamic_cast<const GlobalSymbol*>(b);
        return args.at(it - callee.parameters.begin());
    };
    out.unknown |= in.unknown;
    for (auto b : in.preconditions) out.preconditions.insert(replace(b));
    for (auto effect : in.effects) {
        if (returned || effect.kind != Effect::ReturnAlias)
            out.effects.insert({effect.kind, replace(effect.root), concatenate(prefix, effect.trace)});
    }
    for (auto call : in.calls) {
        for (auto& arg : call.arguments) arg = replace(arg);
        if (!out.calls.contains(call)) {
            call.trace = concatenate(prefix, call.trace);
            out.calls.insert(std::move(call));
        }
    }
    for (auto cb : in.callbacks) {
        for (auto& arg : cb.arguments) arg = replace(arg);
        auto it = std::ranges::find(callee.parameters, cb.formal);
        if (it == callee.parameters.end()) out.unknown = true;
        else {
            cb.trace = concatenate(prefix, cb.trace);
            cb.returned &= returned;
            resolve(it - callee.parameters.begin(), std::move(cb));
        }
    }
}
// Unlike may-effects, initialization is a must fact. Keep only stores proven
// on all paths to an exit, then intersect exits with the same return value.
// Positions are element indices relative to an unchanged formal, never bytes.
using Cells = std::set<std::pair<Binding, uint64_t>>;
std::optional<std::pair<Binding, uint64_t>> storedCell(const IRNode* node) {
    auto stmt = dynamic_cast<const ExprStmt*>(node);
    auto store = stmt ? dynamic_cast<const AssignExpr*>(&stmt->expression) : nullptr;
    if (!store) return {};
    if (auto ptr = dynamic_cast<const DereferenceExpr*>(&store->target)) {
        if (auto b = immutableParameter(&ptr->pointer)) return {{b, 0}};
    }
    auto index = dynamic_cast<const IndexExpr*>(&store->target);
    if (!index || index->indices.size() != 1 || index->object.type.kind != TypeKind::HeapArray) return {};
    auto p = dynamic_cast<const ParameterRefExpr*>(&index->object);
    auto offset = dynamic_cast<const IntegerConstant*>(index->indices.front());
    if (!p || p->variable.writable || !offset || offset->value < 0) return {};
    return {{&p->variable, static_cast<uint64_t>(offset->value)}};
}

Outcomes inferPrefixes(const FunctionDecl& fn, const std::map<Function, Body>& bodies,
                       const Results& facts, size_t limit) {
    if (!fn.body || fn.function.signature.result.kind != TypeKind::Integer ||
        !std::ranges::any_of(fn.parameters, [](auto b) {
            return b->type.kind == TypeKind::Pointer || b->type.kind == TypeKind::HeapArray;
        })) return {};
    for (auto effect : facts.functions.at(&fn.function).effects)
        if (effect.kind == Effect::Consume || effect.kind == Effect::Release ||
            effect.kind == Effect::Invalidate) return {};
    ControlFlow cfg(*fn.body);
    if (cfg.vertices.size() > limit) return {};
    FlowEdges edges;
    size_t stores = 0;
    for (auto& v : cfg.vertices) {
        if (storedCell(v.node) && ++stores > 128) return {};
        edges.push_back(v.successors);
    }
    auto incoming = solveFlow(edges, cfg.entry, Direction::Forward, Cells{},
        [&](size_t i, Cells cells) {
            if (auto cell = storedCell(cfg.vertices[i].node)) cells.insert(*cell);
            return cells;
        }, [](size_t, const Cells& a, const Cells& b) {
            Cells common;
            std::ranges::set_intersection(a, b, std::inserter(common, common.end()));
            return common;
        });
    Outcomes out;
    auto record = [&](int64_t value, Prefixes prefixes) {
        auto [it, fresh] = out.try_emplace(value, std::move(prefixes));
        if (fresh) return;
        std::erase_if(it->second, [&](auto& item) { return !prefixes.contains(item.first); });
        for (auto& [b, n] : it->second) n = std::min(n, prefixes.at(b));
    };
    for (size_t i = 0; i < incoming.size(); ++i) {
        auto r = dynamic_cast<const ReturnStmt*>(cfg.vertices[i].node);
        if (!r || !incoming[i]) continue;
        Prefixes prefix;
        for (auto [b, offset] : *incoming[i])
            if (prefix[b] == offset) ++prefix[b];
        auto result = bodies.at(&fn.function).source(r->result);
        if (auto literal = dynamic_cast<const IntegerConstant*>(result)) {
            record(literal->value, std::move(prefix));
        } else if (auto call = dynamic_cast<const DirectCallExpr*>(result)) {
            auto found = bodies.find(&call->function);
            if (found == bodies.end()) return {};
            auto& callee = facts.functions.at(&call->function).initialized;
            if (callee.empty()) return {};
            auto& formals = found->second.decl->parameters;
            for (auto& [value, written] : callee) {
                auto mapped = prefix;
                for (auto [b, n] : written) {
                    auto pos = std::ranges::find(formals, b);
                    if (pos == formals.end()) continue;
                    if (auto actual = immutableParameter(call->arguments.at(pos - formals.begin())))
                        mapped[actual] = std::max(mapped[actual], n);
                }
                record(value, std::move(mapped));
            }
        } else return {}; // an unclassified return could coincide with any known result
        if (out.size() > std::min<size_t>(limit, 32)) return {};
    }
    return out;
}

}

uint64_t Summary::initializedPrefix(Binding buffer, int64_t result) const {
    auto exit = initialized.find(result);
    if (unknown || exit == initialized.end()) return 0;
    auto pos = exit->second.find(buffer);
    return pos == exit->second.end() ? 0 : pos->second;
}

static Results analyzeImpl(std::span<const Module* const> modules, size_t limit, std::span<const Contract> contracts,
                           const FunctionSet& invalidators = {}) {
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
    // Kosaraju, with explicit stacks for very deep chains. The reverse
    // graph includes functions passed as callbacks as well as direct edges.
    for (auto& [f, body] : bodies) {
        scan(body, contracts);
        auto depend = [&](Function target) {
            auto it = bodies.find(target);
            if (it == bodies.end()) return false;
            if (it->second.users.insert(f).second) body.dependencies.push_back(target);
            return true;
        };
        for (auto& e : body.edges)
            if (!depend(e.target)) body.direct.unknown = true;
        for (auto& [arg, choices] : body.choices)
            for (auto target : choices) depend(target);
        result.functions[f] = body.direct;
    }
    std::vector<Function> order;
    std::set<Function> seen;
    for (auto& [start, unused] : bodies) {
        if (!seen.insert(start).second) continue;
        std::vector<std::pair<Function, size_t>> stack{{start, 0}};
        while (!stack.empty()) {
            auto& [f, index] = stack.back();
            auto& deps = bodies.at(f).dependencies;
            if (index == deps.size()) {
                order.push_back(f);
                stack.pop_back();
            } else {
                auto target = deps[index++];
                if (seen.insert(target).second) stack.emplace_back(target, 0);
            }
        }
    }
    std::vector<std::vector<Function>> groups;
    seen.clear();
    for (auto start : std::views::reverse(order)) {
        if (!seen.insert(start).second) continue;
        auto& group = groups.emplace_back();
        group.push_back(start);
        for (size_t i = 0; i < group.size(); ++i)
            for (auto user : bodies.at(group[i]).users)
                if (seen.insert(user).second) group.push_back(user);
    }

    auto over = [&](const Summary& s) {
        return s.calls.size() + s.effects.size() + s.callbacks.size() + s.preconditions.size() > limit;
    };
    for (size_t id = 0; id < groups.size(); ++id) {
        auto& group = groups[groups.size() - 1 - id];
        std::set<Function> saturated;
        for (auto f : group) {
            result.component.emplace(f, id);
            pending.insert(f);
            queue.push_back(f);
        }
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
                if (over(next)) break;
                auto it = bodies.find(e.target);
                if (it == bodies.end()) continue;
                std::vector<Binding> args;
                for (auto v : e.actuals) args.push_back(body.actual(*v));
                auto resolve = [&](size_t slot, Callback cb) {
                    auto value = e.actuals.at(slot);
                    if (auto choices = body.choices.find(value); choices != body.choices.end()) {
                        for (auto choice : choices->second) {
                            if (over(next)) break;
                            next.calls.insert({choice, cb.arguments, cb.trace});
                            auto target = bodies.find(choice);
                            if (target == bodies.end()) next.unknown = true;
                            else propagate(next, *target->second.decl, result.functions.at(choice),
                                           cb.arguments, cb.trace, [&](size_t, auto) { next.unknown = true; },
                                           cb.returned);
                        }
                    } else if (auto p = immutableParameter(body.source(value)); p && p->type.kind == TypeKind::Function) {
                        cb.formal = p;
                        next.callbacks.insert(std::move(cb));
                    } else next.unknown = true;
                };
                propagate(next, *it->second.decl, result.functions.at(e.target), args,
                          step(f, e.site), resolve, e.returned);
            }
            if (over(next)) {
                next = {};
                next.unknown = true;
                saturated.insert(f);
            }
            if (next == out) continue;
            out = std::move(next);
            for (auto caller : body.users) {
                auto c = result.component.find(caller);
                if (c != result.component.end() && c->second == id && pending.insert(caller).second)
                    queue.push_back(caller);
            }
        }
        for (auto f : group) {
            auto& summary = result.functions.at(f);
            if (!invalidators.empty())
                for (auto& call : summary.calls)
                    if (invalidators.contains(call.target))
                        summary.effects.insert({Effect::Invalidate, call.arguments.empty() ? nullptr : call.arguments.front(), call.trace});
            if (!summary.unknown && summary.callbacks.empty() && group.size() == 1 &&
                !bodies.at(f).users.contains(f))
                summary.initialized = inferPrefixes(*bodies.at(f).decl, bodies, result, limit);
        }
    }
    return result;
}

Results analyze(std::span<const Module* const> modules, size_t limit, const FunctionSet& invalidators) {
    return analyzeImpl(modules, limit, {}, invalidators);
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
    if (verdict == Verdict::Conflict) {
        for (auto& rule : rules) {
            if (!rule.active.contains(&fn.function)) continue;
            for (auto& call : results.functions.at(&fn.function).calls) {
                if (!rule.forbidden.contains(call.target) ||
                    call.arguments.at(rule.modifiedSlot) != fn.parameters.at(rule.protectedSlot)) continue;
                std::string message = fn.function.name + ": forbidden nested call on protected storage";
                for (auto path = call.trace; path; path = path->next) {
                    message += " " + path->caller->name;
                    if (path->site && path->site->origin.line)
                        message += ":" + std::to_string(path->site->origin.line);
                    message += " ->";
                }
                throw std::invalid_argument(message + " " + call.target->name);
            }
        }
    }
    throw std::invalid_argument(fn.function.name + ": cannot prove nested call safety");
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
    FunctionSet invalidators;
    for (auto& contract : contracts) {
        if (!contract.targets.bound.empty() || (contract.kind != Contract::Member && !contract.forbidden.bound.empty()))
            throw std::invalid_argument("Effect rules cannot distinguish erased generic instances");
        if (contract.targets.inverted || (contract.kind == Contract::During && contract.forbidden.inverted))
            throw std::invalid_argument("Call constraint requires a finite domain");
        if (contract.kind == Contract::During) {
            rules.add({contract.targets.finite, contract.forbidden.finite});
            invalidators = invalidators | contract.forbidden.finite;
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
    auto facts = nested ? analyzeImpl(modules, 4096, members, invalidators) : Results{};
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
