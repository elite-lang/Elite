#include "Diagnostic.h"
#include "IRTranslate.h"
#include "IR/Reflection.h"
#include "TypeSystem/InferenceContext.h"
#include "TypeDomain.h"
#include <algorithm>
#include <limits>

namespace Elite::Translater {
using namespace TypeSystem;

static std::string describeRequirement(const Requirement& rule) {
    using Kind = Requirement::Kind;
    if (rule.kind == Kind::Policy || rule.kind == Kind::Reflected) return rule.name;
    if (rule.kind == Kind::Implements) return "Implements(" + diagnosticType(*rule.expected) + ")";
    std::string kind = rule.kind == Kind::Member ? "Member" : rule.kind == Kind::Method ? "Method" : "Operator";
    return kind + "(" + rule.name + (rule.expected ? ", " + diagnosticType(*rule.expected) : "") + ")";
}

// Use only the already elaborated operands. Reporting must not run macros or predicates again.
void Translation::overloadError(const std::string& name, const Candidates& choices,
                                const std::vector<Actual>& actual, bool ambiguous,
                                const ConstraintFailure* failure) {
    OverloadError error((ambiguous ? "Ambiguous overload: " : "No matching overload: ") + name);
    std::string supplied = "arguments (";
    for (size_t i = 0; i < actual.size(); ++i) {
        const auto& arg = actual[i];
        if (i) supplied += ", ";
        if (!arg.keyword.empty()) supplied += arg.keyword + ": ";
        auto type = arg.type ? arg.type : arg.literal;
        supplied += type ? diagnosticType(*type) : "?";
    }
    error.details.push_back(supplied + ")");
    constexpr size_t limit = 3;
    for (size_t i = 0; i < std::min(choices.size(), limit); ++i) {
        auto& fn = *choices[i];
        std::string text = "candidate " + name + "(";
        for (size_t j = 0; j < fn.parameters.size(); ++j) {
            const auto& param = fn.parameters[j];
            if (j) text += ", ";
            text += param.name + ": ";
            if (!param.mode.empty()) text += param.mode + " ";
            auto it = std::ranges::find(fn.placeholders, param.type);
            text += it == fn.placeholders.end() ? diagnosticType(*param.type)
                : fn.variables[it - fn.placeholders.begin()].first;
            if (param.fallback) text += " = ...";
        }
        text += ")";
        bool first = true;
        for (const auto& [variable, rules] : fn.variables) {
            for (const auto& rule : rules) {
                text += (first ? " requires " : ", ") + variable + ": " + describeRequirement(rule);
                first = false;
            }
        }
        error.details.push_back(std::move(text));
    }
    if (choices.size() > limit)
        error.details.push_back(std::to_string(choices.size() - limit) + " more candidates omitted");
    if (failure && failure->rule)
        error.details.push_back(diagnosticType(*failure->type) + " does not satisfy " + describeRequirement(*failure->rule));
    throw error;
}

int Translation::implicitCost(const IR::Type& from, const IR::Type& to) {
    if (&from == &to) return 0;
    if (!inference() || !lossless(from, to)) return -1;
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

void Translation::bindRequirements(Callable& candidate, AST::Parameter param) {
    auto annotation = param.type();
    Requirements constraint;
    if (annotation.is<AST::ApplyType>()) {
        auto args = annotation.as<AST::ApplyType>().arguments();
        if (args.empty()) throw std::invalid_argument("Expected Type(Constraint)");
        if (args.size() > 1 && args.back().is<AST::ValueArgument>()) {
            candidate.guards.push_back(args.back().as<AST::ValueArgument>().expression());
            args.pop_back();
        }
        Translation scope(run, this);
        scope.constraintPolicy();
        constraint = scope.requirements(args);
    }
    candidate.variables.emplace_back(param.name().name(), std::move(constraint));
}

bool Translation::declareGeneric(Callable& candidate, AST::FunctionDecl fn) {
    auto params = fn.parameters();
    if (params.empty()) return false;
    auto first = params.front().type();
    if (!(first.is<AST::NamedType>() && first.as<AST::NamedType>().name() == "Type") &&
        !(first.is<AST::ApplyType>() && first.as<AST::ApplyType>().name() == "Type")) return false;
    Translation pattern(run, this);
    std::set<const IR::Type*> used;
    std::set<std::string> names;
    for (auto p : params) {
        auto annotation = p.type();
        auto name = p.name().name();
        bool plain = annotation.is<AST::NamedType>() && annotation.as<AST::NamedType>().name() == "Type";
        bool constrained = annotation.is<AST::ApplyType>() && annotation.as<AST::ApplyType>().name() == "Type";
        if (!names.insert(name).second || p.defaultValue())
            throw std::invalid_argument("Duplicate or defaulted generic parameter: " + name);
        if (plain || constrained) {
            if (!candidate.parameters.empty()) throw std::invalid_argument("Type parameters must come first");
            auto* token = &placeholder(candidate.variables.size());
            candidate.placeholders.push_back(token);
            pattern.symbols.emplace(name, Meta{token});
            bindRequirements(candidate, p);
            continue;
        }
        if (!p.modifiers().empty())
            throw std::invalid_argument("Mixed compile-time value and generic parameters are unsupported");
        if (annotation.is<AST::RefType>()) throw std::invalid_argument("Generic reference parameters are unsupported");
        auto& formal = pattern.type(annotation);
        TypeTerm{formal}.match(formal, [&](auto& token, auto&) {
            used.insert(&token);
            return true;
        });
        candidate.parameters.push_back({name, &formal, nullptr, {}});
    }
    candidate.resultPattern = &pattern.type(fn.result());
    TypeTerm{*candidate.resultPattern}.match(*candidate.resultPattern, [&](auto& token, auto&) {
        used.insert(&token);
        return true;
    });
    for (size_t i = 0; i < candidate.variables.size(); ++i)
        if (!used.contains(candidate.placeholders[i]))
            throw std::invalid_argument("Cannot infer unused type parameter: " + candidate.variables[i].first);
    if (fn.result().is<AST::RefType>()) throw std::invalid_argument("Cannot return a borrowed reference");
    candidate.generic = fn;
    return true;
}

// Evaluate only after all type variables are bound, in the declaration environment.
// Guards and opaque predicates do not prove an ordering.
CT::Domain Translation::overloadDomain(const Callable& fn) {
    if (!fn.generic || !fn.guards.empty() || fn.variables.size() != 1) return {};
    for (const auto& p : fn.parameters) if (p.type != fn.placeholders.front()) return {};
    Translation owner(*fn.definingUnit);
    auto lower = [&](auto& self, const Requirement& r) -> CT::Domain {
        if (r.kind == Requirement::Kind::Policy && !r.predicate) {
            if (r.expected) return CT::TypeDomain::operand(Meta{r.expected});
            if (auto v = owner.constant(r.name); v && CT::typeValue(*v))
                return CT::TypeDomain::operand(*v);
            if (CT::TypeDomain::builtin(r.name)) return std::make_shared<CT::TypeDomain>(r.name);
        }
        if (r.kind != Requirement::Kind::Reflected || r.children.empty()) return {};
        if (r.name != "inference.AllOf" && r.name != "inference.AnyOf" && r.name != "inference.Not") return {};
        auto result = self(self, r.children.front());
        if (!result) return {};
        if (r.name == "inference.Not") return CT::TypeDomain::combine("~", result);
        for (size_t i = 1; i < r.children.size(); ++i) {
            auto child = self(self, r.children[i]);
            if (!child) return {};
            result = CT::TypeDomain::combine(r.name == "inference.AllOf" ? "&" : "|", result, child);
        }
        return result;
    };
    CT::Domain result = std::make_shared<CT::TypeDomain>("Any");
    for (auto& r : fn.variables.front().second) {
        auto child = lower(lower, r);
        if (!child) return {};
        result = CT::TypeDomain::combine("&", result, child);
    }
    return result;
}

size_t Translation::narrowestDomain(const std::vector<CT::Domain>& sets) {
    for (size_t i = 0; i < sets.size(); ++i) {
        bool wins = true;
        for (size_t j = 0; j < sets.size(); ++j) {
            if (i == j) continue;
            if (!sets[i] || !sets[j] ||
                !CT::TypeDomain::combine("-", sets[i], sets[j])->empty(builder.types) ||
                CT::TypeDomain::combine("-", sets[j], sets[i])->empty(builder.types)) {
                wins = false;
                break;
            }
        }
        if (wins) return i;
    }
    return sets.size();
}

bool Translation::guardsMatch(const Callable& fn, const IR::Types& bindings) {
    if (fn.guards.empty()) return true;
    Translation scope(*fn.definingUnit);
    for (size_t i = 0; i < bindings.size(); ++i)
        scope.symbols.emplace(fn.variables[i].first, Meta{bindings[i]});
    for (auto guard : fn.guards) {
        auto flag = dynamic_cast<const IR::BoolConstant*>(&scope.fold(scope.expression(guard)));
        if (!flag) throw std::invalid_argument("Expected compile-time Bool in where");
        if (!flag->value) return false;
    }
    return true;
}

const IR::FunctionSymbol& Translation::functionReference(const Candidates& choices, const IR::Types& inputs,
        const IR::Type* output, const std::string& name, const IR::FunctionType* exact, bool identityOnly) {
    // Null slots are independent holes. Only concrete components constrain a candidate.
    auto matches = [&](const IR::FunctionType& fn) {
        if (exact) return &fn == exact;
        if (inputs.size() != fn.parameters.size() || (output && output != &fn.result)) return false;
        for (size_t i = 0; i < inputs.size(); ++i)
            if (inputs[i] && inputs[i] != fn.parameters[i]) return false;
        return fn.convention != IR::Convention::CPointer && fn.convention != IR::Convention::CVariadic;
    };
    const Callable* best = nullptr;
    IR::Types bindings;
    int minimum = 0;
    bool tie = false;
    for (auto item : choices) {
        if (item->comptime || !item->staticParameters.empty() ||
            item->parameters.size() != inputs.size()) continue;
        IR::Types solution;
        int rank = 0;
        if (item->generic) {
            InferenceContext solver(item->placeholders, [&](size_t i, const IR::Types& inputs) {
                return solveBounds(inputs, item->variables[i].second, false, item->definingUnit);
            });
            bool fits = !output || solver.equal({*item->resultPattern}, *output, {ConstraintOrigin::Result});
            for (size_t i = 0; fits && i < inputs.size(); ++i)
                fits = !inputs[i] || solver.equal({*item->parameters[i].type}, *inputs[i],
                                    {ConstraintOrigin::FunctionParameter, i});
            if (!fits) continue;
            auto result = solver.solve();
            if (result.failure) continue;
            solution = std::move(result.bindings);
            if (!guardsMatch(*item, solution)) continue;
            rank = overloadRank(0, 0, 0, !item->guards.empty() || std::ranges::any_of(item->variables,
                [](auto& p) { return !p.second.empty(); }) ? 1 : 2);
        } else if (!item->function || !matches(item->function->signature)) continue;
        if (rank < 0 || (best && rank > minimum)) continue;
        tie = best && rank == minimum;
        best = item;
        bindings = std::move(solution);
        minimum = rank;
    }
    if (!best) throw std::invalid_argument("No overload matches Fn type: " + name);
    if (tie) throw std::invalid_argument("Ambiguous function reference: " + name);
    auto& fn = best->generic ? specialize(*best, bindings, identityOnly) : *best->function;
    if (!matches(fn.signature)) throw std::invalid_argument("Incompatible Fn signature: " + name);
    return fn;
}

const IR::Type* Translation::literalType(AST::Expr arg) {
    auto atom = arg;
    bool negative = false;
    if (arg.is<AST::UnaryExpr>()) {
        auto u = arg.as<AST::UnaryExpr>();
        negative = u.op() == "-";
        if (negative || u.op() == "+") atom = u.operand();
    }
    const IR::Type* literal = nullptr;
    if (atom.is<AST::IntLiteral>()) {
        auto n = atom.as<AST::IntLiteral>().value();
        literal = &builder.types.integer(n >= INT32_MIN && n <= int64_t(INT32_MAX) + negative ? 32 : 64);
    } else if (atom.is<AST::WideIntLiteral>()) literal = &builder.types.integer(64, negative);
    else if (atom.is<AST::FloatLiteral>()) literal = &builder.types.floating();
    return literal;
}

bool Translation::needsContext(AST::Expr expr, unsigned depth) const {
    if (depth >= 64 || !expr.is<AST::CallExpr>()) return false;
    auto call = expr.as<AST::CallExpr>();
    auto callee = call.callee();
    std::string package;
    if (callee.is<AST::MemberExpr>()) {
        auto member = callee.as<AST::MemberExpr>();
        if (!member.object().is<AST::Identifier>()) return false;
        package = member.object().as<AST::Identifier>().name();
        if (!visible.qualifiers.contains(package)) return false;
        callee = member.member();
    }
    if (!callee.is<AST::Identifier>()) return false;
    auto name = callee.as<AST::Identifier>().name();
    if (package.empty() && lookup(name)) return false;
    auto options = candidates(name, package);
    if (options.size() != 1) return false;
    auto& choice = *options.front();
    if (!choice.generic && !choice.parameter) return false;
    auto projected = choice.parameter ? runtimePattern(choice) : Callable{};
    const auto& fn = choice.parameter ? projected : choice;
    auto args = call.arguments();
    if (args.size() != fn.parameters.size()) return false;

    // Only defer result variables without independent operand evidence.
    // Each call owns its own set even when signatures share placeholders.
    std::set<const IR::Type*> missing;
    TypeTerm{*fn.resultPattern}.match(*fn.resultPattern, [&](auto& token, auto&) {
        missing.insert(&token);
        return true;
    });
    for (size_t i = 0; i < args.size() && !missing.empty(); ++i) {
        auto arg = args[i];
        auto param = &fn.parameters[i];
        if (arg.is<AST::NamedArg>()) {
            auto named = arg.as<AST::NamedArg>();
            auto it = std::ranges::find(fn.parameters, named.name(), &Callable::Parameter::name);
            if (it == fn.parameters.end()) return false;
            param = &*it;
            arg = named.value();
        }
        if (arg.is<AST::NullLiteral>() || needsContext(arg, depth + 1)) continue;
        if (arg.is<AST::LambdaExpr>() && needsContext(arg.as<AST::LambdaExpr>().body(), depth + 1)) continue;
        TypeTerm{*param->type}.match(*param->type, [&](auto& token, auto&) {
            missing.erase(&token);
            return true;
        });
    }
    return !missing.empty();
}

// Project the descriptor ABI into the same signature the constraint solver
// sees for static functions. This also works on IR-only ELP declarations.
Translation::Callable Translation::runtimePattern(const Callable& target) {
    Callable pattern = target;
    pattern.variables.emplace_back(target.parameter->symbol.name, Requirements{});
    pattern.placeholders.push_back(target.parameter);
    pattern.resultPattern = &target.function->signature.result;
    pattern.parameters.erase(pattern.parameters.begin());
    return pattern;
}

const IR::ValueExpr& Translation::resolveOverload(const std::vector<const Callable*>& choices,
        const std::vector<AST::Expr>& arguments, std::optional<AST::Expr> receiver,
        const IR::Type* hint, const std::string& name) {
    // Elaborate each actual once. Trial translations would duplicate macro
    // expansions, capture bindings and lifetime registrations.
    std::vector<Actual> actual;
    auto append = [&](std::string key, AST::Expr arg) {
        auto literal = literalType(arg);
        bool hole = arg.is<AST::LambdaExpr>() &&
            std::ranges::any_of(arg.as<AST::LambdaExpr>().parameters(), [](auto p) {
                auto t = p.type();
                return t.template is<AST::NamedType>() && t.template as<AST::NamedType>().name() == "_";
            });
        bool deferred = literal || hole || arg.is<AST::NullLiteral>() || needsContext(arg);
        auto value = deferred ? nullptr : &expression(arg);
        actual.push_back({std::move(key), arg, literal, value ? &value->type : nullptr, value});
    };
    if (receiver) append({}, *receiver);
    bool named = false;
    for (auto arg : arguments) {
        std::string key;
        if (arg.is<AST::NamedArg>()) {
            auto pair = arg.as<AST::NamedArg>();
            key = pair.name();
            arg = pair.value();
            named = true;
        } else if (named) throw std::invalid_argument("Positional argument after named argument");
        append(key, arg);
    }

    auto [best, bindings, order, tie, failure] = selectOverload(choices, actual, hint, name);
    if (!best) overloadError(name, choices, actual, false, &failure);
    if (tie) overloadError(name, {best, tie}, actual, true);

    if (best->parameter) {
        auto& type = *bindings.at(0);
        auto& fn = *best->function;
        auto& sig = fn.signature;
        const IR::ValueExpr* tag;
        if (&type == parameter && descriptor) {
            tag = &builder.load(context.create<IR::ParameterRefExpr>(builder.source(), *descriptor));
        } else {
            checkRuntimeType(type);
            tag = &context.create<IR::TypeValueExpr>(builder.source(), *sig.parameters.front(), type);
        }
        IR::Values values(actual.size());
        for (size_t i = 0; i < actual.size(); ++i) {
            auto index = order[i];
            auto formal = sig.parameters[index + 1];
            auto& target = formal == best->parameter ? type : *formal;
            auto& arg = actual[i];
            values[index] = arg.value ? &coerce(*arg.value, target) : &checkedExpression(arg.syntax, target);
        }
        return bindArguments(std::move(values), order, best, [&](IR::Values args) -> const IR::ValueExpr& {
            return context.create<IR::GenericCallExpr>(builder.source(), type, fn, *tag, std::move(args));
        });
    }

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
        auto value = actual[i].value;
        if (actual[i].literal && actual[i].literal->kind != target->kind)
            value = &expected(actual[i].syntax, *actual[i].literal);
        prepared.push_back(value ? &coerce(*value, *target) : nullptr);
    }
    return apply(selected, syntax, prepared);
}

Translation::Selection Translation::selectOverload(const Candidates& choices, std::vector<Actual>& actual,
        const IR::Type* hint, const std::string& name, LambdaProbe* scope) {
    const Callable* best = nullptr;
    int minimum = 0;
    ConstraintFailure failure;
    // Prune with known operands first. No candidate is allowed to translate
    // a lambda body until its input context is unique.
    // Retain all equal-cost solutions until the complete frontier is known.
    // A later candidate may dominate two previously incomparable signatures.
    std::vector<Selection> frontier;
    Candidates viable;
    bool hasHoles = std::ranges::any_of(actual, [](const Actual& a) {
        return !a.type && a.syntax.is<AST::LambdaExpr>();
    });
    auto consider = [&](const Callable& candidate, bool probe) {
        const auto& params = candidate.parameters;
        if (actual.size() > params.size()) return;
        std::vector<bool> used(params.size());
        std::vector<size_t> indices;
        int64_t cost = 0;
        int conversions = 0;
        InferenceContext solver(candidate.placeholders, [&](size_t i, const IR::Types& inputs) {
            return solveBounds(inputs, candidate.variables[i].second, false, candidate.definingUnit,
                               choices.size() == 1 ? &failure : nullptr);
        });
        // Only report a definitive failure. A probe may still lose to another
        // overload, or acquire additional bounds from a later argument.
        auto reject = [&](const InferenceFailure& reason) {
            if (probe || scope || choices.size() != 1) return;
            if (failure.rule && reason.kind == InferenceFailure::Rejected) return;
            auto variable = candidate.variables[reason.variable].first;
            auto message = "No matching overload: " + name + " (";
            if (reason.kind == InferenceFailure::Missing)
                message += "cannot infer " + variable;
            else {
                message += reason.kind == InferenceFailure::Conflict ? "conflicting types for " : "unsatisfied bounds for ";
                message += variable + ": ";
                for (size_t i = 0; i < reason.inputs.size(); ++i) {
                    if (i) message += ", ";
                    message += IR::typeName(*reason.inputs[i]);
                }
            }
            message += ")";
            if (!reason.origin || reason.origin->kind == ConstraintOrigin::Result)
                throw std::invalid_argument(message);
            LocatedError error(actual.at(reason.origin->index).syntax.node()->source, message);
            if (reason.previous && reason.previous->index != reason.origin->index) {
                error.related = actual.at(reason.previous->index).syntax.node()->source;
                error.note = variable + " was fixed to " + IR::typeName(*reason.inputs.front()) + " here";
            }
            throw error;
        };
        auto failedMatch = [&] {
            if (solver.failure()) reject(*solver.failure());
        };
        if (candidate.resultPattern && hint) solver.result({*candidate.resultPattern}, *hint);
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
            if (!candidate.resultPattern) continue;
            auto j = indices.size() - 1;
            if (arg.type) {
                if (!solver.argument({*params[i].type}, *arg.type, {ConstraintOrigin::Argument, j}))
                    return failedMatch();
                continue;
            }
            if (!arg.syntax.is<AST::LambdaExpr>()) continue;
            auto fn = dynamic_cast<const IR::FunctionType*>(params[i].type);
            if (!fn) continue;
            auto lambda = arg.syntax.as<AST::LambdaExpr>();
            auto inputs = lambda.parameters();
            if (inputs.size() != fn->parameters.size()) return;
            for (size_t k = 0; k < inputs.size(); ++k) {
                auto annotation = inputs[k].type();
                auto formal = fn->parameters[k];
                bool hole = annotation.is<AST::NamedType>() && annotation.as<AST::NamedType>().name() == "_";
                if (!hole && !solver.equal({*formal}, type(annotation), {ConstraintOrigin::LambdaParameter, j}))
                    return failedMatch();
                // A direct parameter return relates two slots even when
                // neither is known yet. No closure is emitted during this pass.
                if (formal->kind == IR::TypeKind::Parameter && fn->result.kind == IR::TypeKind::Parameter &&
                    lambda.body().is<AST::Identifier>() &&
                    lambda.body().as<AST::Identifier>().name() == inputs[k].name().name())
                    solver.flow(*formal, fn->result, {ConstraintOrigin::LambdaBody, j});
            }
        }
        // Literal defaults are weaker than evidence from typed arguments
        // or an expected result. Collect all defaults before adding any, so
        // reversing the arguments cannot change the chosen type.
        std::vector<size_t> defaults;
        for (size_t j = 0; j < actual.size(); ++j) {
            auto pattern = params[indices[j]].type;
            if (!actual[j].literal || pattern->kind != IR::TypeKind::Parameter) continue;
            auto slot = std::ranges::find(candidate.placeholders, pattern) - candidate.placeholders.begin();
            auto t = solver.resolve(slot);
            if (t && t->kind == actual[j].literal->kind) {
                try { expected(actual[j].syntax, *t); continue; }
                catch (const std::invalid_argument&) { /* try the default width */ }
            }
            defaults.push_back(j);
        }
        for (auto j : defaults) solver.argument({*params[indices[j]].type}, *actual[j].literal, {ConstraintOrigin::Literal, j});
        auto instantiate = [&](size_t index, const IR::Types& bindings) -> const IR::Type& {
            if (candidate.parameter && params[index].type == candidate.parameter) return *bindings.front();
            if (!candidate.generic) return *params[index].type;
            Translation env(*candidate.definingUnit);
            for (size_t i = 0; i < bindings.size(); ++i)
                env.symbols.emplace(candidate.variables[i].first, Meta{bindings[i]});
            return env.type(candidate.generic->parameters()[bindings.size() + index].type());
        };
        // With multiple candidates, check the lambda shape now and lower
        // its body once, with the winning signature, in apply().
        bool progress;
        do {
            progress = false;
            for (size_t j = 0; j < actual.size(); ++j) {
                auto& arg = actual[j];
                if (!candidate.generic || probe || viable.size() > 1 || arg.type || !arg.syntax.is<AST::LambdaExpr>()) continue;
                auto interim = solver.solve(true);
                if (interim.failure) return reject(*interim.failure);
                auto& partial = interim.bindings;
                auto fn = dynamic_cast<const IR::FunctionType*>(&instantiate(indices[j], partial));
                if (!fn) return;
                auto expr = arg.syntax.as<AST::LambdaExpr>();
                auto inputs = expr.parameters();
                if (fn->parameters.size() != inputs.size()) return;
                bool ready = true;
                for (size_t i = 0; i < inputs.size(); ++i) {
                    auto t = inputs[i].type();
                    if (!t.is<AST::NamedType>() || t.as<AST::NamedType>().name() != "_") continue;
                    auto& hint = *fn->parameters[i];
                    if (!TypeTerm{hint}.concrete()) ready = false;
                }
                if (!ready || TypeTerm{*fn}.concrete()) continue;
                arg.value = &lambda(expr, nullptr, fn->parameters);
                arg.type = &arg.value->type;
                if (!solver.argument({*params[indices[j]].type}, *arg.type, {ConstraintOrigin::LambdaBody, j}))
                    return failedMatch();
                progress = true;
            }
        } while (progress);
        auto result = solver.solve(probe);
        if (result.failure) return reject(*result.failure);
        auto& solution = result.bindings;
        if (!probe && !guardsMatch(candidate, solution)) return;
        for (size_t j = 0; j < actual.size(); ++j) {
            const auto& arg = actual[j];
            const auto& target = instantiate(indices[j], solution);
            if (probe && !TypeTerm{target}.concrete()) {
                auto fn = dynamic_cast<const IR::FunctionType*>(&target);
                if (fn && arg.syntax.is<AST::LambdaExpr>() &&
                    std::ranges::all_of(fn->parameters, [](auto p) { return TypeTerm{*p}.concrete(); }) &&
                    !lambdaCompatible(arg.syntax.as<AST::LambdaExpr>(), *fn)) return;
                continue;
            }
            if (arg.literal) {
                if (target.kind == arg.literal->kind) {
                    try { expected(arg.syntax, target); }
                    catch (const std::invalid_argument&) { return; }
                    if (&target != arg.literal) ++conversions;
                } else {
                    int step = implicitCost(*arg.literal, target);
                    if (step < 0) return;
                    cost += step;
                    ++conversions;
                }
                continue;
            }
            if (!arg.type && arg.syntax.is<AST::LambdaExpr>()) {
                auto fn = dynamic_cast<const IR::FunctionType*>(&target);
                auto inputs = arg.syntax.as<AST::LambdaExpr>().parameters();
                if (!fn || fn->parameters.size() != inputs.size()) return;
                if (!lambdaCompatible(arg.syntax.as<AST::LambdaExpr>(), *fn)) return;
                for (size_t k = 0; k < inputs.size(); ++k) {
                    auto annotation = inputs[k].type();
                    if (annotation.is<AST::NamedType>() && annotation.as<AST::NamedType>().name() == "_") continue;
                    if (&type(annotation) != fn->parameters[k]) return;
                }
                continue;
            }
            if (!arg.type) {
                if (arg.syntax.is<AST::CallExpr>()) {
                    int step = 0;
                    if (!acceptsContext(arg.syntax, target, scope, step)) return;
                    cost += step;
                    if (step) ++conversions;
                    continue;
                }
                if (target.kind != IR::TypeKind::Pointer) return;
                continue;
            }
            if (arg.type == &target) continue;
            int step = implicitCost(*arg.type, target);
            if (step < 0) return;
            cost += step;
            ++conversions;
        }
        for (size_t i = 0; i < params.size(); ++i)
            if (!used[i] && !params[i].fallback) return;
        if (probe) {
            viable.push_back(&candidate);
            return;
        }
        if (cost > INT32_MAX) throw std::invalid_argument("Overload cost overflow: " + name);
        int priority = !candidate.generic ? 0 : !candidate.guards.empty() || std::ranges::any_of(candidate.variables,
            [](auto& p) { return !p.second.empty(); }) ? 1 : 2;
        int rank = choices.size() == 1 && !candidate.generic ? 0 :
            overloadRank(cost, conversions, params.size() - actual.size(), priority);
        if (rank < 0 || (best && rank > minimum)) return;
        if (!best || rank < minimum) frontier.clear();
        minimum = rank;
        best = &candidate;
        frontier.push_back({best, std::move(solution), std::move(indices)});
    };
    if (hasHoles && choices.size() > 1) {
        for (auto candidate : choices) consider(*candidate, true);
    } else viable = choices;
    for (auto candidate : viable) consider(*candidate, false);
    if (frontier.empty()) return {nullptr, {}, {}, nullptr, failure};
    if (frontier.size() == 1) return std::move(frontier.front());
    std::vector<CT::Domain> sets;
    for (auto& choice : frontier) sets.push_back(overloadDomain(*choice.best));
    auto winner = narrowestDomain(sets);
    if (winner < sets.size()) return std::move(frontier[winner]);
    frontier.front().tie = frontier[1].best;
    return std::move(frontier.front());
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

const IR::Type* Translation::solveBounds(const IR::Types& bounds, const Requirements& constraints,
                                          bool diagnose, Run* definition, ConstraintFailure* failure) {
    // A caller may change conversion preferences, but cannot weaken the
    // constraints declared by an imported function.
    auto accepts = [&](const IR::Type& t) {
        if (constraints.empty()) return true;
        Translation owner(*definition);
        return std::ranges::all_of(constraints, [&](const auto& rule) {
            if (owner.satisfies(t, rule)) return true;
            if (failure && bounds.size() == 1) *failure = {&t, &rule};
            return false;
        });
    };
    return ConstraintSolver::common(builder.types, bounds, [&](auto& from, auto& to) {
        return implicitCost(from, to);
    }, [&](auto& target, int64_t total) {
        return promotionRank(target, total);
    }, accepts, diagnose);
}
}
