#include "Diagnostic.h"
#include "IRTranslate.h"
#include "Overload.h"
#include "TypeSystem/ConstraintSolver.h"
#include <algorithm>

namespace Elite::Translater {
namespace A = AST;
namespace I = IR;
using TypeSystem::Requirement;
using K = I::TypeKind;

TypeSystem::Requirements Translation::requirements(const std::vector<A::TypeExpr>& args) {
    TypeSystem::Requirements rules;
    for (auto arg : args) rules.push_back(requirement(arg));
    // A top-level conjunction with Any adds no restriction or overload specificity.
    std::erase_if(rules, [](const Requirement& r) {
        return r.kind == Requirement::Kind::Policy && r.name == "Any";
    });
    return rules;
}

Requirement Translation::requirement(A::TypeExpr expr) {
    using Kind = Requirement::Kind;
    if (expr.is<A::NamedType>()) {
        auto name = expr.as<A::NamedType>().name();
        auto dot = name.rfind('.');
        if (dot == std::string::npos) {
            // Resolve singleton domains in the declaration environment, including aliases.
            if (name != "Any" && name != "Never") {
                if (auto exact = namedType(name))
                    return {Kind::Policy, diagnosticType(*exact), exact};
            }
            return {Kind::Policy, name};
        }

        // Bind once at the declaration site. A caller may import a different
        // package with the same predicate name, or none at all.
        auto options = candidates(name.substr(dot + 1), name.substr(0, dot));
        if (hasTypePredicate(name.substr(0, dot), name.substr(dot + 1))) {
            if (!options.empty()) throw std::invalid_argument("Ambiguous type predicate: " + name);
            return reflectedRequirement(name.substr(0, dot), name.substr(dot + 1), {});
        }
        if (options.empty()) throw std::invalid_argument("Unknown type predicate: " + name);
        auto integer = &builder.types.integer(32);
        auto string = &builder.types.primitive(K::String);
        const I::FunctionSymbol* predicate = nullptr;
        for (auto candidate : options) {
            auto fn = candidate->function;
            if (!fn || !candidate->staticParameters.empty() ||
                fn->signature.convention == I::Convention::CVariadic ||
                fn->signature.parameters != I::Types{integer, integer, string} ||
                fn->signature.result.kind != K::Bool) continue;
            if (predicate) throw std::invalid_argument("Ambiguous type predicate: " + name);
            predicate = fn;
        }
        if (!predicate) throw std::invalid_argument("Expected " + name + "(Int, Int, String) -> Bool");
        return {Kind::Policy, name, nullptr, predicate};
    }
    if (!expr.is<A::ApplyType>()) throw std::invalid_argument("Expected a type constraint");
    auto call = expr.as<A::ApplyType>();
    auto args = call.arguments();
    auto kind = call.name();
    auto dot = kind.rfind('.');
    auto package = dot == std::string::npos ? "inference" : kind.substr(0, dot);
    auto local = dot == std::string::npos ? kind : kind.substr(dot + 1);
    if (dot != std::string::npos && !visible.qualifiers.contains(package))
        throw std::invalid_argument("Unknown package: " + package);
    // Keep the one-argument structural forms and older inference packages.
    bool shorthand = (kind == "Member" || kind == "Method") && args.size() == 1;
    if (!shorthand && hasTypePredicate(package, local)) {
        if (!candidates(local, package).empty())
            throw std::invalid_argument("Ambiguous type predicate: " + kind);
        auto rule = reflectedRequirement(package, local, args);
        if (kind == "Method" && rule.arguments.size() == 2) {
            auto signature = std::get_if<const I::Type*>(&rule.arguments[1]);
            if (signature && (*signature)->kind != K::Function)
                throw std::invalid_argument("Method requires a Fn signature");
        }
        return rule;
    }
    if (dot != std::string::npos) throw std::invalid_argument("Unknown type predicate: " + kind);
    if (kind == "Implements") {
        if (args.size() != 1) throw std::invalid_argument("Expected Implements(Interface)");
        auto& target = type(args.front());
        if (target.kind != K::Struct) throw std::invalid_argument("Expected an OO interface");
        return {Kind::Implements, {}, &target};
    }
    if (kind != "Member" && kind != "Method" && kind != "Operator")
        throw std::invalid_argument("Unknown structural constraint: " + kind);
    if (args.empty() || args.size() > 2 || !args.front().is<A::NamedType>())
        throw std::invalid_argument("Expected " + kind + "(name[, type])");
    auto name = args.front().as<A::NamedType>().name();
    const auto* expected = args.size() == 2 ? &type(args[1]) : nullptr;
    if (kind == "Operator") {
        auto& token = operatorPolicy("operatorToken", name, K::String);
        const auto& op = dynamic_cast<const I::StringConstant&>(token).value;
        if (!isOperator(op)) throw std::invalid_argument("Unknown operator constraint: " + name);
        if (!expected) {
            auto& policy = operatorPolicy("operatorReturnsBool", op, K::Bool);
            if (dynamic_cast<const I::BoolConstant&>(policy).value)
                expected = &builder.types.primitive(K::Bool);
        }
        return {Kind::Operator, op, expected};
    }
    if (kind == "Method" && expected && expected->kind != K::Function)
        throw std::invalid_argument("Method requires a Fn signature");
    return {kind == "Method" ? Kind::Method : Kind::Member, name, expected};
}

// Exact binary capabilities only. Never instantiate a generic or emit a call
// to find out whether a candidate has a usable operator.
const I::Type* Translation::binaryResult(const std::string& op, const I::Type& a, const I::Type& b) {
    const auto* boolean = &builder.types.primitive(K::Bool);
    if (a.kind == K::Struct || b.kind == K::Struct || a.kind == K::Enum || b.kind == K::Enum) {
        const Callable* found = nullptr;
        bool ambiguous = false;
        for (auto c : candidates(op)) {
            if (!c->function || c->comptime || !c->staticParameters.empty() ||
                c->function->signature.parameters != I::Types{&a, &b}) continue;
            if (found && found->definingUnit == &run && c->definingUnit != &run) continue;
            ambiguous = found && (found->definingUnit == &run) == (c->definingUnit == &run);
            found = c;
        }
        if (ambiguous) return nullptr;
        if (found) return &found->function->signature.result;
    }
    if (&a != &b) return nullptr;
    bool equality = op == "==" || op == "!=";
    bool compare = equality || op == "<" || op == ">" || op == "<=" || op == ">=";
    if (compare && (TypeSystem::numeric(a) || a.kind == K::String || a.kind == K::Pointer ||
                    (equality && (a.kind == K::Bool || a.kind == K::Enum)))) return boolean;
    if (a.kind == K::String && op == "+") return &a;
    if (a.kind == K::Bool && (op == "&&" || op == "||")) return boolean;
    if (TypeSystem::numeric(a) && (op == "+" || op == "-" || op == "*" || op == "/")) return &a;
    if (a.kind == K::Integer && (op == "%" || op == "**" || op == "&" || op == "|" ||
                                op == "^" || op == "<<" || op == ">>")) return &a;
    return nullptr;
}

// Each alternative gets a fresh type environment. Never emit the user's
// calls, captures or macro expansions while eliminating alternatives.
struct Translation::LambdaProbe {
    Translation& env;
    unsigned& remaining;
    bool& invalid;
    std::map<std::string, const I::Type*> locals;
    LambdaProbe* caller = nullptr;
    std::map<std::string, A::Expr> arguments;
    unsigned macroDepth = 0;

    const I::Type* macro(A::MacroCall call, const I::Type* hint) {
        if (macroDepth >= 32 || call.body() || !call.callee().is<A::Identifier>()) return nullptr;
        auto source = env.probeMacro(call.callee().as<A::Identifier>().name());
        if (!source) return nullptr;
        auto& [owner, definition] = *source;
        auto body = definition.body().statements();
        auto params = definition.parameters();
        auto actual = call.arguments();
        if (body.size() != 1 || params.size() != actual.size()) return nullptr;
        Translation frame(*owner);
        LambdaProbe child{frame, remaining, invalid, {}, this, {}, macroDepth + 1};
        for (size_t i = 0; i < params.size(); ++i)
            child.arguments.emplace(params[i].name(), actual[i]);
        auto last = body.front();
        if (last.is<A::ReturnStmt>()) {
            auto result = last.as<A::ReturnStmt>().value();
            if (result) return child.probe(result.value(), hint);
        }
        if (last.is<A::ExprStmt>()) return child.probe(last.as<A::ExprStmt>().expression(), hint);
        return nullptr;
    }

    const I::Type* call(A::CallExpr call, const I::Type* hint) {
        auto callee = call.callee();
        auto inputs = call.arguments();
        std::string name, package;
        const I::FunctionType* indirect = nullptr;
        if (callee.is<A::Identifier>()) {
            name = callee.as<A::Identifier>().name();
            if (locals.contains(name) || arguments.contains(name) || env.lookup(name)) {
                auto t = probe(callee);
                if (!t) return nullptr;
                indirect = dynamic_cast<const I::FunctionType*>(t);
                if (!indirect) { invalid = true; return nullptr; }
            }
        } else if (callee.is<A::MemberExpr>()) {
            auto member = callee.as<A::MemberExpr>();
            name = member.member().name();
            auto root = member.object();
            while (root.is<A::MemberExpr>()) {
                auto part = root.as<A::MemberExpr>();
                package = "." + part.member().name() + package;
                root = part.object();
            }
            if (!root.is<A::Identifier>()) return nullptr;
            package = root.as<A::Identifier>().name() + package;
            if (!env.visible.qualifiers.contains(package)) {
                if (!member.object().is<A::Identifier>() || !locals.contains(package) ||
                    locals.at(package)->kind == K::Struct) return nullptr;
                inputs.insert(inputs.begin(), member.object());
                package.clear();
            }
        } else return nullptr;

        std::vector<Actual> actual;
        for (auto arg : inputs) {
            std::string key;
            if (arg.is<A::NamedArg>()) {
                key = arg.as<A::NamedArg>().name();
                arg = arg.as<A::NamedArg>().value();
            }
            auto literal = env.literalType(arg);
            bool deferred = env.inference() && env.needsContext(arg);
            auto type = literal || deferred ? nullptr : probe(arg);
            if (!type && !literal && !deferred && !arg.is<A::NullLiteral>()) return nullptr;
            actual.push_back({key, arg, literal, type});
        }
        Callable local;
        Candidates choices;
        if (indirect) {
            for (auto t : indirect->parameters) local.parameters.push_back({{}, t, nullptr, {}});
            choices.push_back(&local);
        } else {
            choices = env.candidates(name, package);
            if (choices.empty()) return nullptr;
            if (choices.size() == 1 && choices.front()->parameter &&
                choices.front()->parameters.size() == inputs.size() + 1) {
                local = env.runtimePattern(*choices.front());
                choices = {&local};
            }
            for (auto c : choices)
                for (auto& param : c->parameters)
                    if (!param.mode.empty()) return nullptr;
        }
        auto selection = env.selectOverload(choices, actual, hint, name, this);
        auto best = selection.best;
        if (!best || selection.tie) {
            // A projection between OO views needs the full expression checker.
            for (auto& arg : actual)
                if (arg.type && arg.type->kind == K::Struct) return nullptr;
            invalid = true;
            return nullptr;
        }
        if (indirect) return &indirect->result;
        if (best->record) return best->record;
        if (best->parameter && best->resultPattern == best->parameter) return selection.bindings.front();
        if (!best->generic) return &best->function->signature.result;
        Translation signature(*best->definingUnit);
        for (size_t i = 0; i < selection.bindings.size(); ++i)
            signature.symbols.emplace(best->variables[i].first, Meta{selection.bindings[i]});
        return &signature.type(best->generic->result());
    }

    const I::Type* probe(A::Expr e, const I::Type* hint = nullptr) {
        // Shared fuel bounds recursion and repeated expansion of lazy parameters.
        if (!remaining) return nullptr;
        --remaining;
        if (e.is<A::CallExpr>()) return call(e.as<A::CallExpr>(), hint);
        if (e.is<A::MacroCall>()) return macro(e.as<A::MacroCall>(), hint);
        if (e.is<A::Identifier>()) {
            auto name = e.as<A::Identifier>().name();
            if (auto it = locals.find(name); it != locals.end()) return it->second;
            if (auto it = arguments.find(name); it != arguments.end())
                return caller->probe(it->second, hint);
            if (auto b = env.lookup(name))
                if (auto var = std::get_if<const I::VariableSymbol*>(b)) return &(*var)->type;
            return nullptr;
        }
        if (e.is<A::BoolLiteral>()) return &env.builder.types.primitive(K::Bool);
        if (e.is<A::StringLiteral>()) return &env.builder.types.primitive(K::String);
        if (e.is<A::IntLiteral>()) return &env.builder.types.integer(32);
        if (e.is<A::FloatLiteral>()) return &env.builder.types.floating();
        if (e.is<A::MemberExpr>()) {
            auto m = e.as<A::MemberExpr>();
            auto base = probe(m.object());
            if (!base) return nullptr;
            if (auto ptr = dynamic_cast<const I::PointerType*>(base)) base = &ptr->element;
            if (auto record = dynamic_cast<const I::StructType*>(base))
                for (auto field : env.context.definition(record->symbol).fields)
                    if (field->name == m.member().name()) return &field->type;
            invalid = true;
        }
        if (e.is<A::UnaryExpr>()) {
            auto u = e.as<A::UnaryExpr>();
            auto operand = probe(u.operand());
            if (!operand || operand->kind == K::Struct || operand->kind == K::Enum) return nullptr;
            if (u.op() == "!") {
                if (operand->kind != K::Bool) invalid = true;
                return operand;
            }
            if (u.op() == "+" || u.op() == "-" || u.op() == "~") {
                if (!TypeSystem::numeric(*operand) || (u.op() == "~" && operand->kind != K::Integer)) invalid = true;
                return operand;
            }
        }
        if (e.is<A::BinaryExpr>()) {
            auto x = e.as<A::BinaryExpr>();
            auto left = probe(x.left());
            auto right = probe(x.right());
            if (!left || !right || left->kind == K::Pointer || right->kind == K::Pointer) return nullptr;
            if (left != right && TypeSystem::numeric(*left) && TypeSystem::numeric(*right)) return nullptr;
            auto result = env.binaryResult(x.op(), *left, *right);
            if (!result && left->kind != K::Struct && right->kind != K::Struct) invalid = true;
            return result;
        }
        return nullptr;
    }
};


// Collect constraints without lowering later expressions or executing macros.
// An alias carries the same value type, but a write to it cannot initialize us.
Translation::LocalHints Translation::localHints(A::VarDecl decl, size_t arity) {
    LocalHints result{nullptr, I::Types(arity, nullptr)};
    if (currentStatements.empty() || currentStatements.front().node() != decl.node()) return result;
    auto name = decl.name().name();
    std::set<std::string> aliases{name};
    // Slot zero represents the declaration, followed by lambda argument sinks.
    // Each subsequent declaration owns a distinct slot even when names shadow.
    struct Slot {
        I::Types bounds;
        std::vector<size_t> consumers;
        bool inferWrites = false;
    };
    std::vector<Slot> slots(1 + arity);
    slots[0].inferWrites = !decl.initializer();
    std::map<std::string, size_t> later{{name, 0}};
    I::Types targets;
    auto add = [](I::Types& bounds, const I::Type* t) {
        if (!t || std::ranges::find(bounds, t) != bounds.end()) return false;
        bounds.push_back(t);
        return true;
    };
    auto constrain = [&](size_t destination, A::Expr e) {
        auto& bounds = slots[destination].bounds;
        if (auto t = literalType(e)) add(bounds, t);
        else if (e.is<A::BoolLiteral>()) add(bounds, &builder.types.primitive(K::Bool));
        else if (e.is<A::StringLiteral>()) add(bounds, &builder.types.primitive(K::String));
        else if (e.is<A::Identifier>()) {
            auto id = e.as<A::Identifier>().name();
            if (auto it = later.find(id); it != later.end())
                slots[it->second].consumers.push_back(destination);
            else if (auto binding = lookup(id))
                if (auto var = std::get_if<const I::VariableSymbol*>(binding)) add(bounds, &(*var)->type);
        }
    };
    auto refers = [&](A::Expr e) {
        return e.is<A::Identifier>() && aliases.contains(e.as<A::Identifier>().name());
    };
    auto inspect = [&](auto&& self, A::Expr e, unsigned depth) -> void {
        if (depth >= 64) return;
        if (e.is<A::BinaryExpr>()) {
            auto b = e.as<A::BinaryExpr>();
            self(self, b.left(), depth + 1);
            self(self, b.right(), depth + 1);
        } else if (e.is<A::AssignExpr>()) {
            auto a = e.as<A::AssignExpr>();
            if (a.op() == "=" && a.target().is<A::Identifier>()) {
                auto it = later.find(a.target().as<A::Identifier>().name());
                if (it != later.end() && slots[it->second].inferWrites) constrain(it->second, a.value());
            }
            self(self, a.value(), depth + 1);
        } else if (e.is<A::CallExpr>()) {
            auto call = e.as<A::CallExpr>();
            auto args = call.arguments();
            bool direct = refers(call.callee()) && args.size() == arity;
            for (size_t i = 0; i < args.size(); ++i) {
                if (direct) constrain(i + 1, args[i]);
                self(self, args[i], depth + 1);
            }
        }
    };
    // Share type bounds across paths, but keep names local to each arm.
    // DefiniteAssignment checks which writes actually reach a read.
    auto scoped = [&](auto action) {
        auto outerAliases = aliases;
        auto outerLater = later;
        bool fallsThrough = action();
        aliases.swap(outerAliases);
        later.swap(outerLater);
        return fallsThrough;
    };
    auto visit = [&](auto&& self, A::Stmt stmt, unsigned depth) -> bool {
        if (depth >= 64) return false;
        auto branch = [&](A::Stmt body) {
            return scoped([&] { return self(self, body, depth + 1); });
        };
        if (stmt.is<A::Block>()) {
            return scoped([&] {
                for (auto child : stmt.as<A::Block>().statements())
                    if (!self(self, child, depth + 1)) return false;
                return true;
            });
        } else if (stmt.is<A::IfStmt>()) {
            auto cond = stmt.as<A::IfStmt>();
            inspect(inspect, cond.condition(), 0);
            bool yes = branch(cond.thenBranch());
            auto other = cond.elseBranch();
            bool no = !other || branch(other.value());
            return yes || no;
        } else if (stmt.is<A::MatchStmt>()) {
            auto match = stmt.as<A::MatchStmt>();
            inspect(inspect, match.subject(), 0);
            bool fallsThrough = false;
            for (auto arm : match.arms()) fallsThrough |= branch(arm.body());
            return fallsThrough;
        } else if (stmt.is<A::ForStmt>()) {
            auto loop = stmt.as<A::ForStmt>();
            return scoped([&] {
                if (!self(self, loop.init(), depth + 1)) return false;
                inspect(inspect, loop.condition(), 0);
                branch(loop.body());
                inspect(inspect, loop.step(), 0);
                return true;
            });
        } else if (stmt.is<A::WhileStmt>() || stmt.is<A::DoWhileStmt>() || stmt.is<A::DoUntilStmt>()) {
            auto loop = [&](auto node) {
                inspect(inspect, node.condition(), 0);
                branch(node.body());
            };
            if (stmt.is<A::WhileStmt>()) loop(stmt.as<A::WhileStmt>());
            else if (stmt.is<A::DoWhileStmt>()) loop(stmt.as<A::DoWhileStmt>());
            else loop(stmt.as<A::DoUntilStmt>());
        } else if (stmt.is<A::VarDecl>()) {
            auto d = stmt.as<A::VarDecl>();
            auto id = d.name().name();
            aliases.erase(id);
            const I::Type* annotation = nullptr;
            if (d.type() && d.type().value().is<A::NamedType>())
                annotation = namedType(d.type().value().as<A::NamedType>().name());
            if (d.initializer()) {
                auto init = d.initializer().value();
                if (refers(init)) {
                    if (annotation) add(targets, annotation);
                    else if (!d.type()) aliases.insert(id);
                }
                inspect(inspect, init, 0);
            }
            auto slot = slots.size();
            slots.emplace_back();
            if (annotation) add(slots[slot].bounds, annotation);
            else if (!d.type() || (d.type().value().is<A::NamedType>() &&
                                    d.type().value().as<A::NamedType>().name() == "_")) {
                if (d.initializer()) constrain(slot, d.initializer().value());
                else slots[slot].inferWrites = true;
            }
            later[id] = slot;
        } else if (stmt.is<A::ExprStmt>()) {
            inspect(inspect, stmt.as<A::ExprStmt>().expression(), 0);
        } else if (stmt.is<A::ReturnStmt>()) {
            auto value = stmt.as<A::ReturnStmt>().value();
            if (value) {
                if (function && refers(value.value())) add(targets, &function->signature.result);
                inspect(inspect, value.value(), 0);
            }
            return false;
        } else return false;
        return true;
    };
    for (auto stmt : currentStatements.subspan(1)) {
        if (!visit(visit, stmt, 0)) break;
    }
    // Propagate each new bound once per slot. Cycles without seeds stay
    // unresolved. Merge only after convergence so traversal order is irrelevant.
    std::vector<std::pair<size_t, const I::Type*>> pending;
    for (size_t i = 0; i < slots.size(); ++i)
        for (auto t : slots[i].bounds) pending.emplace_back(i, t);
    while (!pending.empty()) {
        auto [source, t] = pending.back();
        pending.pop_back();
        for (auto dest : slots[source].consumers)
            if (add(slots[dest].bounds, t)) pending.emplace_back(dest, t);
    }
    if (!decl.initializer()) {
        result.target = solveBounds(slots[0].bounds, {}, true);
    } else if (!arity && targets.size() == 1) result.target = targets.front();
    for (size_t i = 0; i < arity; ++i)
        result.inputs[i] = solveBounds(slots[i + 1].bounds, {}, false);
    return result;
}
// Trial calls share the enclosing lambda's names and recursion budget.
// A failed candidate must not poison the next probe or emit any IR.
bool Translation::acceptsContext(A::Expr expr, const I::Type& target, LambdaProbe* scope, int& cost) {
    unsigned remaining = 256;
    bool invalid = false;
    LambdaProbe local{*this, remaining, invalid, {}, nullptr, {}};
    auto& trial = scope ? *scope : local;
    auto previous = trial.invalid;
    trial.invalid = false;
    auto result = trial.probe(expr, &target);
    bool rejected = trial.invalid;
    trial.invalid = previous;
    if (rejected) return false;
    if (!result) return true; // Full checking still happens in apply().
    cost = implicitCost(*result, target);
    return cost >= 0;
}

bool Translation::lambdaCompatible(A::LambdaExpr lambda, const I::FunctionType& fn) {
    auto args = lambda.parameters();
    if (args.size() != fn.parameters.size()) return false;
    unsigned remaining = 256;
    bool invalid = false;
    LambdaProbe probe{*this, remaining, invalid, {}, nullptr, {}};
    for (size_t i = 0; i < args.size(); ++i)
        probe.locals.emplace(args[i].name().name(), fn.parameters[i]);
    auto body = lambda.body();
    auto hint = TypeSystem::TypeTerm{fn.result}.concrete() ? &fn.result : nullptr;
    auto result = probe.probe(body, hint);
    if (invalid) return false;
    if (!result || result == &fn.result || !TypeSystem::TypeTerm{fn.result}.concrete()) return true;
    if (result->kind == K::Struct && fn.result.kind == K::Struct) return true;
    if ((body.is<A::IntLiteral>() || body.is<A::FloatLiteral>()) && result->kind == fn.result.kind)
        return true;
    return implicitCost(*result, fn.result) >= 0;
}
}
