#include "ValueFlow.h"
#include "IR/Schema.h"
#include <algorithm>
#include <limits>

namespace Elite::Translater {
namespace {
using namespace IR;
using Binding = const VariableSymbol*;
using Kind = VariableGraph::Kind;
using Range = std::optional<Interval>;
using Int = std::int64_t;

// Bound operands to the signed Int32 domain. Even endpoint products then
// fit in the host's int64_t. Overflow in the Elite type loses the fact.
Range limits(const Type& type) {
    if (type.kind == TypeKind::Bool) return Interval{0, 1};
    auto t = dynamic_cast<const IntegerType*>(&type);
    if (!t || !t->bits || t->bits > (t->isSigned ? 32u : 31u)) return {};
    auto width = Int{1} << (t->bits - unsigned(t->isSigned));
    return Interval{t->isSigned ? -width : 0, width - 1};
}

Range checked(const Type& t, Int low, Int high) {
    auto domain = limits(t);
    if (!domain || low < domain->low || high > domain->high || low > high) return {};
    return Interval{low, high};
}

Binding direct(const Expr& e) {
    auto load = dynamic_cast<const LoadExpr*>(&e);
    if (!load) return nullptr;
    if (auto v = dynamic_cast<const LocalRefExpr*>(&load->place)) return &v->variable;
    if (auto v = dynamic_cast<const ParameterRefExpr*>(&load->place)) return &v->variable;
    return nullptr;
}

Range lookup(const Ranges& ranges, Binding v) {
    auto it = ranges.find(v);
    return it == ranges.end() ? Range{} : it->second;
}

Range compare(CompareOp op, Interval a, Interval b) {
    bool same = a.low == a.high && a.low == b.low && a.high == b.high;
    bool disjoint = a.high < b.low || b.high < a.low;
    switch (op) {
    case CompareOp::Equal: return Interval{same, !disjoint};
    case CompareOp::NotEqual: return Interval{disjoint, !same};
    case CompareOp::Less: return Interval{a.high < b.low, a.low < b.high};
    case CompareOp::LessEqual: return Interval{a.high <= b.low, a.low <= b.high};
    case CompareOp::Greater: return compare(CompareOp::Less, b, a);
    case CompareOp::GreaterEqual: return compare(CompareOp::LessEqual, b, a);
    }
    return {};
}

// Evaluate only pure subtrees. A post-increment anywhere in an RHS prevents
// reconstructing its old value from the state at the final store.
Range evaluate(const Expr& e, const Ranges& ranges) {
    if (!limits(e.type)) return {};
    if (auto x = dynamic_cast<const IntegerConstant*>(&e)) return checked(e.type, x->value, x->value);
    if (auto x = dynamic_cast<const BoolConstant*>(&e)) return Interval{x->value, x->value};
    if (auto v = direct(e)) return lookup(ranges, v);
    if (auto x = dynamic_cast<const UnaryExpr*>(&e)) {
        auto a = evaluate(x->operand, ranges);
        if (!a) return {};
        if (x->operation == UnaryOp::Negate) return checked(e.type, -a->high, -a->low);
        if (x->operation == UnaryOp::Not) return Interval{!a->high, !a->low};
    }
    if (auto x = dynamic_cast<const ConversionExpr*>(&e); x && x->operation == Conversion::Numeric) {
        if (auto a = evaluate(x->operand, ranges)) return checked(e.type, a->low, a->high);
    }
    if (auto x = dynamic_cast<const CompareExpr*>(&e)) {
        auto a = evaluate(x->left, ranges), b = evaluate(x->right, ranges);
        if (a && b) return compare(x->operation, *a, *b);
    }
    if (auto x = dynamic_cast<const BinaryExpr*>(&e)) {
        auto a = evaluate(x->left, ranges), b = evaluate(x->right, ranges);
        if (!a || !b) return {};
        switch (x->operation) {
        case BinaryOp::Add: return checked(e.type, a->low + b->low, a->high + b->high);
        case BinaryOp::Subtract: return checked(e.type, a->low - b->high, a->high - b->low);
        case BinaryOp::Multiply: {
            auto [lo, hi] = std::minmax({a->low * b->low, a->low * b->high,
                                         a->high * b->low, a->high * b->high});
            return checked(e.type, lo, hi);
        }
        case BinaryOp::Divide:
            if (b->low == b->high && b->low != 0) {
                auto l = a->low / b->low, h = a->high / b->low;
                return checked(e.type, std::min(l, h), std::max(l, h));
            }
            break;
        default: break;
        }
    }
    return {};
}

Range definition(const IRNode& node, const Ranges& ranges, Binding v) {
    if (auto decl = dynamic_cast<const VariableDeclStmt*>(&node)) return evaluate(*decl->initializer, ranges);
    if (auto let = dynamic_cast<const LetExpr*>(&node)) return evaluate(let->initializer, ranges);
    if (auto assign = dynamic_cast<const AssignExpr*>(&node)) return evaluate(assign->value, ranges);
    if (auto inc = dynamic_cast<const PostfixExpr*>(&node)) {
        auto a = lookup(ranges, v);
        int step = inc->operation == BinaryOp::Add ? 1 : -1;
        if (a) return checked(v->type, a->low + step, a->high + step);
    }
    return {};
}

struct Fact {
    bool feasible = true;
    Ranges ranges;
    bool operator==(const Fact&) const = default;
};

struct Solver {
    const VariableGraph& graph;
    const BindingSet& addressed;
    std::set<Int> thresholds;

    void assume(Fact& fact, VariableGraph::Assumption edge) const {
        const auto& e = *edge.condition;
        if (auto value = evaluate(e, fact.ranges); value && value->low == value->high) {
            fact.feasible = bool(value->low) == edge.truth;
            return;
        }
        if (auto v = direct(e); v && !addressed.contains(v)) {
            fact.ranges[v] = {edge.truth, edge.truth};
            return;
        }
        auto cmp = dynamic_cast<const CompareExpr*>(&e);
        if (!cmp) return;
        auto v = direct(cmp->left);
        bool reverse = !v;
        if (reverse) v = direct(cmp->right);
        if (!v || addressed.contains(v)) return;
        auto domain = limits(v->type);
        auto bound = evaluate(reverse ? cmp->left : cmp->right, fact.ranges);
        if (!domain || !bound || bound->low != bound->high) return;
        auto r = lookup(fact.ranges, v).value_or(*domain);
        auto n = bound->low;
        auto less = [&](bool inclusive) {
            if (edge.truth != reverse) r.high = std::min(r.high, n - !inclusive);
            else r.low = std::max(r.low, n + inclusive);
        };
        switch (cmp->operation) {
        case CompareOp::Less: less(reverse); break;
        case CompareOp::LessEqual: less(!reverse); break;
        case CompareOp::Greater: reverse = !reverse; less(reverse); break;
        case CompareOp::GreaterEqual: reverse = !reverse; less(!reverse); break;
        case CompareOp::Equal:
        case CompareOp::NotEqual:
            if ((cmp->operation == CompareOp::Equal) == edge.truth) {
                r = {std::max(r.low, n), std::min(r.high, n)};
            } else if (r.low == n) ++r.low;
            else if (r.high == n) --r.high;
            break;
        }
        if (r.low > r.high) fact.feasible = false;
        else fact.ranges[v] = r;
    }

    Fact transfer(size_t i, Fact f) const {
        if (!f.feasible) return f;
        if (auto it = graph.assumptions.find(i); it != graph.assumptions.end()) assume(f, it->second);
        auto& p = graph.points[i];
        if (!p.binding) return f;
        if (p.kind == Kind::Define && !addressed.contains(p.binding)) {
            auto result = definition(*p.node, f.ranges, p.binding);
            if (result) f.ranges[p.binding] = *result;
            else f.ranges.erase(p.binding);
        } else if (p.kind != Kind::Read) f.ranges.erase(p.binding);
        return f;
    }

    Fact join(size_t i, Fact a, const Fact& b) const {
        if (!a.feasible) return b;
        if (!b.feasible) return a;
        auto loop = dynamic_cast<const LoopStmt*>(graph.points[i].node);
        for (auto it = a.ranges.begin(); it != a.ranges.end();) {
            auto other = lookup(b.ranges, it->first);
            if (!other) { it = a.ranges.erase(it); continue; }
            auto& r = it->second;
            Interval hull{std::min(r.low, other->low), std::max(r.high, other->high)};
            // Widen expanding loop bounds to guard thresholds, then the
            // type limit. Convergence does not depend on the trip count.
            if (loop) {
                auto domain = *limits(it->first->type);
                if (hull.low < r.low) {
                    auto t = thresholds.upper_bound(hull.low);
                    hull.low = t == thresholds.begin() ? domain.low : std::max(domain.low, *std::prev(t));
                }
                if (hull.high > r.high) {
                    auto t = thresholds.lower_bound(hull.high);
                    hull.high = t == thresholds.end() ? domain.high : std::min(domain.high, *t);
                }
            }
            r = hull;
            ++it;
        }
        return a;
    }

    RangeFacts solve() {
        for (auto& [id, edge] : graph.assumptions)
            if (auto cmp = dynamic_cast<const CompareExpr*>(edge.condition))
                for (auto operand : {&cmp->left, &cmp->right})
                    if (auto n = dynamic_cast<const IntegerConstant*>(operand)) thresholds.insert(n->value);
        auto facts = solveFlow(graph.edges, graph.entry, Direction::Forward, Fact{},
            [&](size_t i, const Fact& f) { return transfer(i, f); },
            [&](size_t i, const Fact& a, const Fact& b) { return join(i, a, b); });
        RangeFacts result;
        result.in.resize(facts.size());
        result.out.resize(facts.size());
        for (size_t i = 0; i < facts.size(); ++i) {
            if (!facts[i] || !facts[i]->feasible) continue;
            auto out = transfer(i, *facts[i]);
            if (out.feasible) result.out[i] = std::move(out.ranges);
            result.in[i] = std::move(facts[i]->ranges);
        }
        return result;
    }
};
}

ByFunction<RangeFacts> RangeAnalysis::operator()(ModuleAnalyses& analyses) const {
    ByFunction<RangeFacts> results;
    auto& escapes = analyses.get<EscapeAnalysis>();
    for (auto& [fn, graph] : analyses.get<VariableAccessAnalysis>())
        results.emplace(fn, Solver{graph, escapes.at(fn).addressed, {}}.solve());
    return results;
}

ByFunction<std::map<const IR::LoadExpr*, std::int64_t>>
ConstantPropagation::operator()(ModuleAnalyses& analyses) const {
    ByFunction<std::map<const LoadExpr*, Int>> results;
    auto& ranges = analyses.get<RangeAnalysis>();
    for (auto& [fn, graph] : analyses.get<VariableAccessAnalysis>()) {
        auto& values = results[fn];
        std::set<const LoadExpr*> unknown;
        auto& before = ranges.at(fn).in;
        for (size_t i = 0; i < graph.points.size(); ++i) {
            auto& p = graph.points[i];
            auto load = dynamic_cast<const LoadExpr*>(p.node);
            if (!before[i] || !load || !direct(*load) || p.kind != Kind::Read) continue;
            auto r = lookup(*before[i], p.binding);
            if (!r || r->low != r->high) unknown.insert(load);
            else if (auto [it, fresh] = values.emplace(load, r->low); !fresh && it->second != r->low)
                unknown.insert(load);
        }
        for (auto load : unknown) values.erase(load);
    }
    return results;
}

const IR::Module& propagateConstants(IR::IRContext& ctx, ModuleAnalyses& analyses) {
    const auto& constants = analyses.get<ConstantPropagation>();
    std::map<const LoadExpr*, Int> values;
    for (auto& [fn, table] : constants) values.insert(table.begin(), table.end());
    if (values.empty()) return analyses.module();
    auto& result = rewrite(ctx, analyses.module(), [&](const IRNode& n) -> const IRNode& {
        auto it = values.find(dynamic_cast<const LoadExpr*>(&n));
        if (it == values.end()) return n;
        auto origin = n.origin;
        origin.generatedFrom = n.id;
        auto& type = it->first->type;
        if (type.kind == TypeKind::Bool) return ctx.create<BoolConstant>(origin, type, it->second != 0);
        return ctx.create<IntegerConstant>(origin, type, it->second);
    });
    return static_cast<const Module&>(result);
}

void forEachValue(ModuleAnalyses& analyses,
                  const std::function<void(const VariableGraph::Point&, Range, bool)>& callback) {
    const auto& ranges = analyses.get<RangeAnalysis>();
    const auto& escape = analyses.get<EscapeAnalysis>();
    const auto& graphs = analyses.get<VariableAccessAnalysis>();
    for (auto member : analyses.module().members) {
        auto fn = dynamic_cast<const FunctionDecl*>(member);
        if (!fn || !fn->body) continue;
        auto& points = graphs.at(&fn->function).points;
        auto& facts = ranges.at(&fn->function);
        auto& info = escape.at(&fn->function);
        for (size_t i = 0; i < points.size(); ++i) {
            auto& p = points[i];
            if (!p.binding || !facts.in[i]) continue;
            auto& state = p.kind == Kind::Define ? facts.out[i] : facts.in[i];
            callback(p, lookup(*state, p.binding), info.escapes.contains(p.binding));
        }
    }
}
}
