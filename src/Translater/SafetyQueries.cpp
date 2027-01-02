#include "SafetyQueries.h"
#include <limits>

namespace Elite::Translater::Safety {
using namespace IR;
namespace {
template<class Map>
const auto* findFact(const Map& map, Function f) {
    auto it = map.find(f);
    return it == map.end() ? nullptr : &it->second;
}

struct Effects {
    MaySet<Region> reads, writes;
    MaySet<Binding> escapes, aliases;
};

struct EffectIndex {
    ByFunction<Effects> operator()(ModuleAnalyses& a) const {
        ByFunction<Effects> index;
        for (auto& [f, summary] : a.get<CallAnalysis>().functions) {
            auto& e = index[f];
            bool opaque = summary.unknown || !summary.callbacks.empty();
            e.reads.unknown = e.writes.unknown = e.escapes.unknown = e.aliases.unknown = opaque;
            for (auto& [kind, root, trace] : summary.effects) {
                // Summary effects widen projections to their whole root.
                if (kind == Effect::Read || kind == Effect::Write || kind == Effect::Release) {
                    auto& set = kind == Effect::Read ? e.reads : e.writes;
                    if (root) set.known.insert(Region{root, {}, {}});
                    else set.unknown = true;
                } else if (kind == Effect::ReturnAlias || kind == Effect::Escape) {
                    auto& set = kind == Effect::ReturnAlias ? e.aliases : e.escapes;
                    if (root) set.known.insert(root);
                    else set.unknown = true;
                }
            }
        }
        return index;
    }
};

struct EscapeIndex {
    ByFunction<MaySet<Binding>> operator()(ModuleAnalyses& a) const {
        ByFunction<MaySet<Binding>> result;
        auto& local = a.get<EscapeAnalysis>();
        for (auto& [f, effects] : a.get<EffectIndex>()) {
            auto& set = result.emplace(f, effects.escapes).first->second;
            if (auto info = findFact(local, f))
                set.known.insert(info->escapes.begin(), info->escapes.end());
            else set.unknown = true;
        }
        return result;
    }
};

template<class T>
const MaySet<T>& unknown() {
    static const MaySet<T> value{{}, true};
    return value;
}

struct RegionAnalysis {
    Regions operator()(ModuleAnalyses& a) const { return Regions(&a); }
};

Bound plus(Bound base, Bound delta) {
    if (base.constant == 0) return delta;
    if (delta.constant == 0) return base;
    if (!base.constant || !delta.constant ||
        *delta.constant > std::numeric_limits<uint64_t>::max() - *base.constant) return {};
    return {*base.constant + *delta.constant};
}

Region direct(Binding b) {
    auto array = dynamic_cast<const ArrayType*>(&b->type);
    return {b, {0}, {array ? array->length : 1}, Storage::Direct};
}
}

Bound Regions::endpoint(const ValueExpr* expr) const {
    if (auto c = dynamic_cast<const IntegerConstant*>(expr); c && c->value >= 0)
        return {static_cast<uint64_t>(c->value)};
    if (auto c = dynamic_cast<const UnsignedConstant*>(expr)) return {c->value};
    auto load = dynamic_cast<const LoadExpr*>(expr);
    if (!load) return {};
    if (auto p = dynamic_cast<const ParameterRefExpr*>(&load->place); p && !p->variable.writable)
        return {std::nullopt, &p->variable};
    // Consult the solver only for an actual local load. ConstantPropagation
    // requires agreement across every feasible occurrence of this IR node.
    auto local = dynamic_cast<const LocalRefExpr*>(&load->place);
    if (analyses && local) {
        auto owner = dynamic_cast<Function>(local->variable.owner);
        if (auto facts = findFact(analyses->get<ConstantPropagation>(), owner)) {
            if (auto it = facts->find(load); it != facts->end() && it->second >= 0)
                return {static_cast<uint64_t>(it->second)};
        }
    }
    return {};
}

const Region& Regions::get(const Expr& e) const {
    auto found = cache.find(&e);
    if (found != cache.end()) return found->second;
    return cache.emplace(&e, describe(e)).first->second;
}

Region Regions::describe(const Expr& e) const {
    if (auto slice = dynamic_cast<const SliceExpr*>(&e)) {
        auto base = get(slice->object);
        if (!base.root) return {};
        // Overflow invalidates the whole projection. Keeping just one
        // endpoint could still prove disjointness in the opposite direction.
        auto project = [&](const ValueExpr* expr, Bound& out) {
            if (!expr) return true;
            auto delta = endpoint(expr);
            auto sum = plus(base.first, delta);
            if (base.first.constant && delta.constant && !sum.constant) return false;
            out = sum;
            return true;
        };
        if (!project(slice->upper, base.last) || !project(slice->lower, base.first)) return {};
        return base;
    }
    if (auto load = dynamic_cast<const LoadExpr*>(&e)) {
        switch (load->type.kind) {
        case TypeKind::Pointer: case TypeKind::Reference: case TypeKind::Slice:
        case TypeKind::HeapArray: case TypeKind::String: case TypeKind::Class:
            // A handle's slot is distinct from the storage it names.
            if (auto p = dynamic_cast<const ParameterRefExpr*>(&load->place); p && !p->variable.writable)
                return {&p->variable, {0}, {}};
            return {};
        default: return get(load->place);
        }
    }
    if (auto p = dynamic_cast<const LocalRefExpr*>(&e)) return direct(&p->variable);
    if (auto p = dynamic_cast<const ParameterRefExpr*>(&e)) return direct(&p->variable);
    if (auto p = dynamic_cast<const GlobalRefExpr*>(&e)) return direct(&p->variable);
    if (auto p = dynamic_cast<const AddressOfExpr*>(&e)) return get(p->place);
    if (auto p = dynamic_cast<const BorrowExpr*>(&e)) return get(p->place);
    if (auto field = dynamic_cast<const FieldRefExpr*>(&e)) {
        if (field->object.type.kind != TypeKind::Struct ||
            dynamic_cast<const IndexExpr*>(&field->object)) return {};
        auto base = get(field->object);
        if (!base.root || base.storage != Storage::Direct) return {};
        base.fields.push_back(&field->field);
        auto array = dynamic_cast<const ArrayType*>(&field->type);
        base.first = {0};
        base.last = {array ? array->length : 1};
        return base;
    }
    if (auto index = dynamic_cast<const IndexExpr*>(&e)) {
        if (index->object.type.kind != TypeKind::Array || index->indices.size() != 1 ||
            index->type.kind == TypeKind::Array ||
            dynamic_cast<const IndexExpr*>(&index->object)) return {};
        auto base = get(index->object);
        if (!base.root) return {};
        base.first = endpoint(index->indices.front());
        base.last = plus(base.first, {1});
        return base;
    }
    return {};
}

const ControlFlow* Queries::cfg(Function f) const {
    return findFact(analyses.get<ControlFlowAnalysis>(), f);
}
const VariableGraph* Queries::accesses(Function f) const {
    return findFact(analyses.get<VariableAccessAnalysis>(), f);
}
const Summary* Queries::summary(Function f) const {
    return findFact(analyses.get<CallAnalysis>().functions, f);
}
CallView Queries::calls(Function f) const {
    auto s = summary(f);
    if (!s) return {unknown<Invocation>().known, true};
    return {s->calls, s->unknown || !s->callbacks.empty()};
}
const MaySet<Region>& Queries::reads(Function f) const {
    auto e = findFact(analyses.get<EffectIndex>(), f);
    return e ? e->reads : unknown<Region>();
}
const MaySet<Region>& Queries::writes(Function f) const {
    auto e = findFact(analyses.get<EffectIndex>(), f);
    return e ? e->writes : unknown<Region>();
}
const MaySet<Binding>& Queries::returnsAlias(Function f) const {
    auto e = findFact(analyses.get<EffectIndex>(), f);
    return e ? e->aliases : unknown<Binding>();
}
const MaySet<Binding>& Queries::escapes(Function f) const {
    auto e = findFact(analyses.get<EscapeIndex>(), f);
    return e ? *e : unknown<Binding>();
}
const Region& Queries::region(const Expr& e) const {
    return analyses.get<RegionAnalysis>().get(e);
}
Verdict Queries::alias(const Expr& a, const Expr& b) const {
    return analyses.get<RegionAnalysis>().alias(a, b);
}

std::optional<Lifetime> Queries::lifetime(Function f, size_t point) const {
    auto graph = accesses(f);
    if (!graph || point >= graph->points.size()) return {};
    auto b = graph->points[point].binding;
    if (!b) return {};
    auto& assigned = analyses.get<DefiniteAssignment>().at(f);
    auto& live = analyses.get<Liveness>().at(f);
    if (!assigned.in[point] || !assigned.out[point] || !live.in[point] || !live.out[point]) return {};
    auto& ssa = analyses.get<SSAAnalysis>().at(f);
    auto& escape = analyses.get<EscapeAnalysis>().at(f);
    return Lifetime{assigned.in[point]->contains(b), assigned.out[point]->contains(b),
                    live.in[point]->contains(b), live.out[point]->contains(b),
                    escape.addressed.contains(b), escape.escapes.contains(b),
                    ssa.readVersion[point], ssa.writeVersion[point]};
}

std::optional<Interval> Queries::range(Function f, size_t point) const {
    auto graph = accesses(f);
    if (!graph || point >= graph->points.size()) return {};
    auto& p = graph->points[point];
    if (!p.binding) return {};
    auto& facts = analyses.get<RangeAnalysis>().at(f);
    auto& state = p.kind == VariableGraph::Kind::Define ? facts.out[point] : facts.in[point];
    if (!state) return {};
    auto it = state->find(p.binding);
    if (it == state->end()) return {};
    return it->second;
}
}
