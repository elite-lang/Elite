#include "IRTranslate.h"
#include "IR/Reflection.h"
#include <algorithm>
#include <limits>

namespace Elite::Translater {
namespace {
using namespace IR;

bool numeric(const Type& type) {
    return type.kind == TypeKind::Integer || type.kind == TypeKind::Float;
}

// A package may restrict or rank safe conversions, never turn an explicit
// narrowing cast into an implicit one. Check the entire source range.
bool lossless(const Type& from, const Type& to) {
    auto src = dynamic_cast<const IntegerType*>(&from);
    auto dst = dynamic_cast<const IntegerType*>(&to);
    if (dst)
        return src && (!src->isSigned || dst->isSigned) &&
               src->bits - src->isSigned <= dst->bits - dst->isSigned;
    auto fp = dynamic_cast<const FloatType*>(&to);
    if (!fp) return false;
    if (src) return src->bits - src->isSigned <= (fp->bits == 32 ? 24u : 53u);
    auto real = dynamic_cast<const FloatType*>(&from);
    return real && real->bits <= fp->bits;
}
}

int Translation::implicitCost(const IR::Type& from, const IR::Type& to) {
    if (&from == &to) return 0;
    if (!lossless(from, to)) return -1;
    return conversionCost(from, to);
}

const IR::ValueExpr& Translation::coerce(const IR::ValueExpr& value, const IR::Type& target) {
    if (&value.type == &target || !inference() || !numeric(value.type) || !numeric(target))
        return value;
    if (implicitCost(value.type, target) < 0)
        throw std::invalid_argument("No implicit conversion from " + IR::typeName(value.type) +
                                    " to " + IR::typeName(target) + ", use an explicit cast");
    return context.create<IR::ConversionExpr>(value.origin, target, IR::Conversion::Numeric, value);
}

bool Translation::declareGeneric(Callable& candidate, AST::FunctionDecl fn) {
    std::map<std::string, int> indices;
    std::set<std::string> names;
    for (auto p : fn.parameters()) {
        auto annotation = p.type();
        auto name = p.name().name();
        bool plain = annotation.is<AST::NamedType>() && annotation.as<AST::NamedType>().name() == "Type";
        bool constrained = annotation.is<AST::ApplyType>() && annotation.as<AST::ApplyType>().name() == "Type";
        if (!plain && !constrained && indices.empty()) return false;
        if (!names.insert(name).second || p.defaultValue())
            throw std::invalid_argument("Duplicate or defaulted generic parameter: " + name);
        if (plain || constrained) {
            if (!candidate.parameters.empty()) throw std::invalid_argument("Type parameters must come first");
            std::string constraint;
            if (constrained) {
                auto args = annotation.as<AST::ApplyType>().arguments();
                if (args.size() != 1 || !args.front().is<AST::NamedType>())
                    throw std::invalid_argument("Expected Type(Constraint)");
                constraint = args.front().as<AST::NamedType>().name();
            }
            indices.emplace(name, candidate.variables.size());
            candidate.variables.emplace_back(name, constraint);
            continue;
        }
        if (annotation.is<AST::RefType>()) throw std::invalid_argument("Generic reference parameters are unsupported");
        auto it = annotation.is<AST::NamedType>() ? indices.find(annotation.as<AST::NamedType>().name()) : indices.end();
        if (it == indices.end()) candidate.parameters.push_back({name, &type(annotation), nullptr, {}});
        else candidate.parameters.push_back({name, nullptr, nullptr, {}, it->second});
    }
    if (indices.empty()) return false;
    for (auto& [name, index] : indices)
        if (!std::ranges::any_of(candidate.parameters, [&](auto& p) { return p.variable == index; }))
            throw std::invalid_argument("Cannot infer unused type parameter: " + name);
    if (fn.result().is<AST::RefType>()) throw std::invalid_argument("Cannot return a borrowed reference");
    candidate.generic = fn;
    return true;
}

const IR::ValueExpr& Translation::resolveOverload(const std::vector<const Callable*>& choices,
        const std::vector<AST::Expr>& arguments, std::optional<AST::Expr> receiver) {
    const auto& group = *choices.front();
    auto name = group.generic ? group.generic->name().name() : group.function->name.substr(0, group.function->name.find('$'));
    if (!inference()) throw std::invalid_argument("Import inference to resolve overload: " + name);

    // Elaborate each actual once. Trial translations would duplicate macro
    // expansions, capture bindings and lifetime registrations.
    struct Actual {
        std::string keyword;
        const IR::ValueExpr* value;
        AST::Expr syntax;
    };
    std::vector<Actual> actual;
    if (receiver) actual.push_back({{}, &expression(*receiver), *receiver});
    bool named = false;
    for (auto arg : arguments) {
        std::string key;
        if (arg.is<AST::NamedArg>()) {
            auto pair = arg.as<AST::NamedArg>();
            key = pair.name();
            arg = pair.value();
            named = true;
        } else if (named) throw std::invalid_argument("Positional argument after named argument");
        actual.push_back({key, arg.is<AST::NullLiteral>() ? nullptr : &expression(arg), arg});
    }

    const Callable* best = nullptr;
    int minimum = 0;
    IR::Types bindings;
    bool tie = false;
    std::vector<size_t> order;
    auto consider = [&](const Callable& candidate) {
        const auto& params = candidate.parameters;
        if (actual.size() > params.size()) return;
        std::vector<bool> used(params.size());
        std::vector<size_t> indices;
        int64_t cost = 0;
        int conversions = 0;
        std::vector<IR::Types> bounds(candidate.variables.size());
        for (const auto& arg : actual) {
            size_t i = indices.size();
            if (!arg.keyword.empty()) {
                auto it = std::ranges::find(params, arg.keyword, &Callable::Parameter::name);
                if (it == params.end()) return;
                i = it - params.begin();
            }
            if (used[i]) return;
            used[i] = true;
            indices.push_back(i);
            if (params[i].variable >= 0 && arg.value) {
                auto& set = bounds[params[i].variable];
                if (std::ranges::find(set, &arg.value->type) == set.end()) set.push_back(&arg.value->type);
            }
        }
        IR::Types solution;
        for (size_t i = 0; i < bounds.size(); ++i) {
            auto* t = solveBounds(bounds[i], candidate.variables[i].second, false, candidate.definingUnit);
            if (!t) return;
            solution.push_back(t);
        }
        for (size_t j = 0; j < actual.size(); ++j) {
            const auto& arg = actual[j];
            const auto& formal = params[indices[j]];
            const auto& target = formal.type ? *formal.type : *solution[formal.variable];
            if (!arg.value) {
                if (target.kind != IR::TypeKind::Pointer) return;
                continue;
            }
            if (&arg.value->type == &target) continue;
            int step = implicitCost(arg.value->type, target);
            if (step < 0) return;
            cost += step;
            ++conversions;
        }
        for (size_t i = 0; i < params.size(); ++i)
            if (!used[i] && !params[i].fallback) return;
        if (cost > INT32_MAX) throw std::invalid_argument("Overload cost overflow: " + name);
        int priority = !candidate.generic ? 0 : std::ranges::any_of(candidate.variables,
            [](auto& p) { return !p.second.empty(); }) ? 1 : 2;
        int rank = overloadRank(cost, conversions, params.size() - actual.size(), priority);
        if (rank < 0 || (best && rank > minimum)) return;
        tie = best && rank == minimum;
        minimum = rank;
        bindings = std::move(solution);
        best = &candidate;
        order = std::move(indices);
    };
    for (auto candidate : choices) consider(*candidate);
    if (!best) throw std::invalid_argument("No matching overload: " + name);
    if (tie) throw std::invalid_argument("Ambiguous overload: " + name);

    const auto& fn = best->generic ? specialize(*best, bindings) : *best->function;
    Callable selected = *best;
    selected.function = &fn;
    for (size_t i = 0; i < selected.parameters.size(); ++i)
        selected.parameters[i].type = fn.signature.parameters[i];
    std::vector<AST::Expr> syntax;
    IR::Values prepared;
    if (receiver) syntax.push_back(*receiver);
    syntax.insert(syntax.end(), arguments.begin(), arguments.end());
    for (size_t i = 0; i < actual.size(); ++i) {
        auto target = fn.signature.parameters[order[i]];
        prepared.push_back(actual[i].value ? &coerce(*actual[i].value, *target) : nullptr);
    }
    return apply(selected, syntax, prepared);
}

// Each operand constrains a single unknown result type T by source -> T.
// Solve all bounds together so permutation or repetition cannot change T.
void Translation::unify(IR::Values& values) {
    if (values.size() < 2 || !inference()) return;
    IR::Types bounds;
    for (auto* v : values) {
        if (!numeric(v->type)) return; // Non-numeric rules use nominal identity.
        if (std::ranges::find(bounds, &v->type) == bounds.end()) bounds.push_back(&v->type);
    }
    if (bounds.size() == 1) return;
    auto* result = solveBounds(bounds, {}, true);
    for (auto& v : values) v = &coerce(*v, *result);
}

const IR::Type* Translation::solveBounds(const IR::Types& bounds, const std::string& constraint,
                                          bool diagnose, Run* definition) {
    // A caller may change conversion preferences, but cannot weaken the
    // constraints declared by an imported function.
    auto accepts = [&](const IR::Type& t) {
        return constraint.empty() || Translation(*definition).satisfies(t, constraint);
    };
    if (bounds.empty()) return nullptr;
    if (bounds.size() == 1) return accepts(*bounds.front()) ? bounds.front() : nullptr;
    for (auto* t : bounds) if (!numeric(*t)) return nullptr;
    IR::Types candidates;
    for (unsigned bits : {8, 16, 32, 64}) {
        candidates.push_back(&builder.types.integer(bits));
        candidates.push_back(&builder.types.integer(bits, false));
    }
    for (unsigned bits : {32, 64}) candidates.push_back(&builder.types.floating(bits));

    const IR::Type* best = nullptr;
    int64_t minimum = std::numeric_limits<int64_t>::max();
    bool tie = false;
    for (auto* target : candidates) {
        int64_t score = 0;
        for (auto* bound : bounds) {
            int cost = implicitCost(*bound, *target);
            if (cost < 0) { score = -1; break; }
            score += cost;
        }
        if (score < 0 || score > minimum || !accepts(*target)) continue;
        tie = score == minimum;
        minimum = score;
        best = target;
    }
    if (!best || tie) {
        if (!diagnose) return nullptr;
        std::string types;
        for (auto* bound : bounds) types += (types.empty() ? "" : ", ") + IR::typeName(*bound);
        throw std::invalid_argument((tie ? "Ambiguous common type for " : "No lossless common type for ") + types);
    }
    return best;
}
}
