#include "IRTranslate.h"
#include "IR/Reflection.h"
#include "Comptime.h"
#include "Ownership.h"
#include <set>
#include <charconv>
#include <cmath>
#include <algorithm>

namespace Elite {
namespace Translater {

namespace A = AST;
namespace I = IR;

struct Translation::Callable {
    struct Parameter {
        std::string name;
        const I::Type* type;
        const I::ValueExpr* fallback;
        std::string mode;
    };
    const I::FunctionSymbol* function = nullptr;
    const I::StructType* record = nullptr;
    std::vector<Parameter> parameters;
    Run* definingUnit = nullptr;
};

struct Translation::Run {
    const IRTranslate& pass;
    I::IRContext& context;
    const I::ModuleSymbol* module;
    std::map<std::string, Callable> callables;
    std::map<std::string, const Callable*> exports;
    std::map<std::string, const I::Type*> namedTypes;
    std::map<std::string, A::MacroDecl> macros;
    std::map<std::string, A::FunctionDecl> generators;
    std::map<std::string, Meta> globals;
    std::map<std::string, Run*> imports;
    std::map<std::string, std::set<std::string>> qualifiers;

    // Locals win. Search only direct imports, and allow qualified calls even
    // when an unqualified reference would be ambiguous.
    template<class Table>
    Run& imported(const std::string& name, Table Run::*table, const std::string& kind,
                  const std::string& qualifier = {}) {
        if (!qualifier.empty() && !qualifiers.contains(qualifier))
            throw std::invalid_argument("Unknown package: " + qualifier);
        Run* match = nullptr;
        for (auto& [path, dep] : imports) {
            if (!qualifier.empty() && !qualifiers.at(qualifier).contains(path)) continue;
            if (!(dep->*table).contains(name)) continue;
            if (match)
                throw std::invalid_argument("Ambiguous " + kind + ": " + name + " in " +
                                            match->module->name + " and " + path);
            match = dep;
        }
        if (!match) throw std::invalid_argument("Unknown " + kind + ": " + (qualifier.empty() ? "" : qualifier + ".") + name);
        return *match;
    }

    I::Declarations generated;
    unsigned steps = 100000;
    std::map<const I::FunctionSymbol*, A::FunctionDecl> sources;
    std::map<const I::FunctionSymbol*, const I::FunctionDecl*> definitions;
    std::map<std::string, A::ConstDecl> pending;
    std::set<std::string> evaluating;
    Ownership ownership;
    unsigned serial = 0;
    unsigned depth = 0;
    unsigned remaining = 10000;

    Run(const IRTranslate& p, I::IRContext& c, const I::ModuleSymbol* m = nullptr)
        : pass(p), context(c), module(m) {}
};

Translation::Translation(Run& r, Translation* outer)
    : context(r.context), builder(context), run(r), parent(outer),
      function(outer ? outer->function : nullptr), localOwner(outer ? outer->localOwner : nullptr),
      loop(outer ? outer->loop : nullptr) {}

static I::Origin source(const A::Syntax& syntax) {
    const auto& range = syntax.node()->source;
    I::Origin origin;
    origin.line = range.line;
    origin.column = range.column;
    return origin;
}

// Nested translations can share a builder. Restore its origin even on failure.
struct SourceScope {
    I::IRBuilder& builder;
    I::Origin saved;
    SourceScope(I::IRBuilder& b, const A::Syntax& node)
        : builder(b), saved(b.setSource(source(node))) {}
    ~SourceScope() { builder.setSource(std::move(saved)); }
};

class LocatedError : public std::invalid_argument {
public:
    LocatedError(A::SourceRange range, const std::string& reason)
        : std::invalid_argument(std::to_string(range.line) + ":" +
                                std::to_string(range.column) + ": " + reason) {}
};

template<class F>
static decltype(auto) located(const A::Syntax& syntax, F&& translate) {
    try {
        return translate();
    } catch (const OwnershipError& error) {
        throw LocatedError({0, 0, error.at.line, error.at.column}, error.what());
    } catch (const LocatedError&) {
        throw;
    } catch (const std::invalid_argument& e) {
        if (!syntax.node()->source.line) throw;
        throw LocatedError(syntax.node()->source, e.what());
    }
}

static std::string identifier(A::Expr e) {
    if (!e.is<A::Identifier>()) throw std::invalid_argument("Expected identifier, got " + e.kind());
    return e.as<A::Identifier>().name();
}

const Translation::Binding* Translation::lookup(const std::string& name) const {
    for (auto scope = this; scope; scope = scope->parent) {
        auto it = scope->symbols.find(name);
        if (it == scope->symbols.end()) continue;
        return &it->second;
    }
    return nullptr;
}

Translation::Symbols Translation::snapshot() const {
    Symbols visible;
    for (auto scope = this; scope; scope = scope->parent)
        visible.insert(scope->symbols.begin(), scope->symbols.end());
    return visible;
}

const Translation::Meta* Translation::constant(const std::string& name) const {
    if (auto binding = lookup(name)) return std::get_if<Meta>(binding);
    auto it = run.globals.find(name);
    return it == run.globals.end() ? nullptr : &it->second;
}

const I::Type* Translation::namedType(const std::string& name) {
    if (auto value = constant(name)) {
        if (auto type = std::get_if<const I::Type*>(value)) return *type;
        return nullptr;
    }
    if (auto t = I::builtinType(builder.types, name)) return t;
    if (auto it = run.namedTypes.find(name); it != run.namedTypes.end()) return it->second;
    return nullptr;
}

static bool metaType(A::TypeExpr annotation, bool syntax) {
    return annotation.is<A::NamedType>() &&
           annotation.as<A::NamedType>().name() == (syntax ? "Syntax" : "Type");
}

bool Translation::matchesMeta(A::TypeExpr annotation, const Meta& value) {
    return (std::holds_alternative<const I::Type*>(value) && metaType(annotation, false)) ||
           (std::holds_alternative<Template>(value) && metaType(annotation, true));
}

const I::ValueExpr& Translation::lambda(A::LambdaExpr expr, const I::Type& expected) {
    auto signature = dynamic_cast<const I::FunctionType*>(&expected);
    auto params = expr.parameters();
    if (!signature || signature->parameters.size() != params.size())
        throw std::invalid_argument("Lambda requires a matching Fn signature");
    auto origin = source(expr);
    auto name = "$lambda" + std::to_string(run.serial++);
    const auto& symbol = context.create<I::FunctionSymbol>(origin, name, *signature, run.module);
    Translation body(run, this);
    body.localOwner = body.function = &symbol;
    body.loop = nullptr;
    body.lambdaFrame = true;
    I::Parameters parameters;
    for (size_t i = 0; i < params.size(); ++i) {
        auto p = params[i];
        auto id = p.name().name();
        const auto& t = type(p.type());
        if (p.defaultValue() || &t != signature->parameters[i] || body.symbols.contains(id))
            throw std::invalid_argument("Invalid lambda parameter: " + id);
        const auto& param = context.create<I::ParameterSymbol>(source(p), id, t, false, &symbol);
        body.symbols.emplace(id, &param);
        parameters.push_back(&param);
    }
    const auto& result = body.checkedExpression(expr.body(), signature->result);
    const auto& ret = context.create<I::ReturnStmt>(origin, symbol, &result);
    const auto& block = context.create<I::BlockStmt>(origin, I::Statements{&ret});
    run.generated.push_back(&context.create<I::FunctionDecl>(origin, symbol, std::move(parameters), &block,
                                                              false, std::move(body.captures)));
    if (body.snapshots.empty()) return context.create<I::FunctionRefExpr>(origin, symbol);
    return context.create<I::ClosureExpr>(origin, expected, symbol, std::move(body.snapshots));
}

const I::ValueExpr& Translation::checkedExpression(A::Expr expr, const I::Type& expected) {
    if (expr.is<A::LambdaExpr>())
        return lambda(expr.as<A::LambdaExpr>(), expected);
    return this->expected(expr, expected);
}

static bool aggregate(const I::Type* t) {
    return t->kind == I::TypeKind::Struct || t->kind == I::TypeKind::Array ||
           t->kind == I::TypeKind::Function;
}

Translation::Meta Translation::invoke(const std::string& name, std::vector<Meta> args) {
    if (name == "Fn") {
        if (args.empty()) throw std::invalid_argument("Fn requires a result type");
        I::Types types;
        for (auto& arg : args) {
            auto t = std::get_if<const I::Type*>(&arg);
            if (!t) throw std::invalid_argument("Expected Type in Fn");
            types.push_back(*t);
        }
        auto result = types.back();
        types.pop_back();
        auto cc = aggregate(result) || std::ranges::any_of(types, aggregate) ? I::Convention::Elite : I::Convention::C;
        return &builder.types.function(std::move(types), *result, cc);
    }
    auto it = run.generators.find(name);
    if (it == run.generators.end()) throw std::invalid_argument("Unknown type function: " + name);
    if (run.depth >= 64 || !run.remaining)
        throw std::invalid_argument("Compile-time evaluation limit: " + name);
    --run.remaining;
    ++run.depth;
    struct Guard { unsigned& depth; ~Guard() { --depth; } } guard{run.depth};
    auto fn = it->second;
    auto params = fn.parameters();
    if (args.size() != params.size()) throw std::invalid_argument("Wrong argument count: " + name);
    Translation frame(run);
    for (size_t i = 0; i < params.size(); ++i) {
        auto p = params[i];
        if (p.defaultValue() || !matchesMeta(p.type(), args[i]) ||
            !frame.symbols.emplace(p.name().name(), args[i]).second)
            throw std::invalid_argument("Invalid compile-time argument: " + p.name().name());
    }
    for (auto stmt : fn.body().value().statements()) {
        if (stmt.is<A::VarDecl>() && frame.bindConstant(stmt.as<A::VarDecl>())) continue;
        if (stmt.is<A::ReturnStmt>()) {
            auto result = stmt.as<A::ReturnStmt>().value();
            if (result) {
                if (fn.result().is<A::ApplyType>()) {
                    const auto& expected = frame.type(fn.result());
                    auto ref = dynamic_cast<const I::FunctionRefExpr*>(&frame.checkedExpression(result.value(), expected));
                    if (!ref || &ref->type != &expected)
                        throw std::invalid_argument("Generated function signature mismatch: " + name);
                    return &ref->function;
                }
                auto value = frame.evaluate(result.value());
                if (value && matchesMeta(fn.result(), *value))
                    return *value;
            }
            throw std::invalid_argument("Compile-time result type mismatch: " + name);
        }
        throw std::invalid_argument("Unsupported compile-time statement: " + stmt.kind());
    }
    throw std::invalid_argument("Missing compile-time return: " + name);
}

bool Translation::shadowsBuiltin(const std::string& name) const {
    if (lookup(name)) return true;
    return run.pending.contains(name) || run.globals.contains(name) || run.callables.contains(name) || run.generators.contains(name) ||
        std::ranges::any_of(run.imports, [&](auto& entry) { return entry.second->exports.contains(name); });
}

std::optional<Translation::Meta> Translation::evaluate(A::Expr expr) {
    if (auto reflected = reflect(expr)) return reflected;
    if (expr.is<A::Identifier>()) {
        auto name = identifier(expr);
        if (auto value = constant(name)) {
            if (std::holds_alternative<const I::ConstantExpr*>(*value)) return {};
            return *value;
        }
        if (lookup(name)) return {};
        if (auto type = namedType(name)) return type;
    }
    if (expr.is<A::QuoteExpr>()) {
        // Snapshot names now. A returned quote can outlive its generator frame.
        auto env = std::shared_ptr<Translation>(new Translation(run));
        env->localOwner = localOwner;
        env->symbols = snapshot();
        auto fragment = expr.as<A::QuoteExpr>().fragment().as<A::Expr>();
        return Template([env, fragment]() -> const I::ValueExpr& { return env->expression(fragment); });
    }
    if (expr.is<A::CallExpr>()) {
        auto call = expr.as<A::CallExpr>();
        if (!call.callee().is<A::Identifier>()) return {};
        auto name = identifier(call.callee());
        if (name != "Fn" && !run.generators.contains(name)) return {};
        if (lookup(name)) return {};
        std::vector<Meta> values;
        for (auto arg : call.arguments()) {
            auto value = evaluate(arg);
            if (!value) throw std::invalid_argument("Expected compile-time argument to " + name);
            values.push_back(*value);
        }
        return invoke(name, std::move(values));
    }
    return {};
}

const I::ConstantExpr& Translation::fold(const I::ValueExpr& expr) {
    return foldScalar(context, builder.source(), expr, [&](const I::FunctionSymbol& fn) -> const I::FunctionDecl& {
        auto it = run.sources.find(&fn);
        if (it != run.sources.end()) return define(it->second);
        for (auto& [path, dep] : run.imports)
            if (auto found = dep->definitions.find(&fn); found != dep->definitions.end() && found->second)
                return *found->second;
        throw std::invalid_argument("No compile-time body for " + fn.name);
    }, run.steps);
}

const I::ConstantExpr& Translation::scalar(A::ConstDecl decl) {
    if (run.depth >= 64) throw std::invalid_argument("Compile-time dependency limit");
    ++run.depth;
    struct Guard { unsigned& depth; ~Guard() { --depth; } } guard{run.depth};
    auto target = decl.type() ? &type(decl.type().value()) : nullptr;
    auto init = decl.initializer();
    const auto& value = fold(target ? expected(init, *target) : expression(init));
    if (target && target != &value.type)
        throw std::invalid_argument("Constant type mismatch: " + decl.name().name());
    return value;
}

bool Translation::bindConstant(A::VarDecl decl) {
    if (!decl.initializer()) return false;
    auto value = evaluate(decl.initializer().value());
    if (!value) return false;
    auto name = decl.name().name();
    if (auto scalar = std::get_if<const I::ConstantExpr*>(&*value)) {
        if (decl.type() && &type(decl.type().value()) != &(*scalar)->type)
            throw std::invalid_argument("Reflection result type mismatch: " + name);
    } else if (auto fn = std::get_if<const I::FunctionSymbol*>(&*value)) {
        if (decl.type() && &type(decl.type().value()) != &(*fn)->signature)
            throw std::invalid_argument("Function binding signature mismatch: " + name);
    } else if (decl.type() && !matchesMeta(decl.type().value(), *value))
        throw std::invalid_argument("Compile-time binding type mismatch: " + name);
    if (!symbols.emplace(name, *value).second)
        throw std::invalid_argument("Duplicate variable: " + name);
    return true;
}

const I::Type& Translation::type(A::TypeExpr syntax) {
    if (syntax.is<A::RefType>()) {
        auto ref = syntax.as<A::RefType>();
        return builder.types.pointer(type(ref.base()), ref.mode() == "mut ref");
    }
    if (syntax.is<A::PointerType>()) {
        auto base = syntax.as<A::PointerType>().base();
        bool writable = !base.is<A::ConstType>();
        if (!writable) base = base.as<A::ConstType>().base();
        return builder.types.pointer(type(base), writable);
    }
    if (syntax.is<A::RectArrayType>()) {
        auto array = syntax.as<A::RectArrayType>();
        auto dimensions = array.remaining();
        dimensions.insert(dimensions.begin(), array.first());
        I::Shape shape;
        for (auto dim : dimensions) {
            if (!dim.is<A::IntLiteral>() || dim.as<A::IntLiteral>().value() < 0)
                throw std::invalid_argument("Expected a non-negative fixed array length");
            shape.push_back(dim.as<A::IntLiteral>().value());
        }
        return builder.types.array(type(array.element()), std::move(shape));
    }
    if (syntax.is<A::ArrayType>()) {
        auto array = syntax.as<A::ArrayType>();
        auto size = array.size();
        if (!size) return builder.types.heapArray(type(array.element()), 1);
        auto length = dynamic_cast<const I::IntegerConstant*>(&fold(expression(size.value())));
        if (!length || length->value < 0)
            throw std::invalid_argument("Expected a non-negative fixed array length");
        return builder.types.array(type(array.element()), length->value);
    }
    if (syntax.is<A::FunctionType>()) {
        auto fn = syntax.as<A::FunctionType>();
        I::Types args;
        for (auto p : fn.parameters()) args.push_back(&type(p));
        return builder.types.function(std::move(args), type(fn.result()));
    }
    if (syntax.is<A::ApplyType>()) {
        auto call = syntax.as<A::ApplyType>();
        std::vector<Meta> args;
        for (auto arg : call.arguments()) args.emplace_back(&type(arg));
        auto value = invoke(call.name(), std::move(args));
        if (auto t = std::get_if<const I::Type*>(&value)) return **t;
        throw std::invalid_argument("Expected a type from " + call.name());
    }
    auto name = syntax.as<A::NamedType>().name();
    if (auto result = namedType(name)) return *result;
    return located(syntax, [&]() -> const I::Type& {
        auto separator = name.rfind('.');
        if (separator == std::string::npos)
            return *run.imported(name, &Run::namedTypes, "type").namedTypes.at(name);
        auto path = name.substr(0, separator);
        auto local = name.substr(separator + 1);
        return *run.imported(local, &Run::namedTypes, "type", path).namedTypes.at(local);
    });
}

void Translation::declareType(A::Decl decl) {
    auto name = decl.is<A::EnumDecl>() ? decl.as<A::EnumDecl>().name().name()
                                       : decl.as<A::StructDecl>().name().name();
    if (I::builtinType(builder.types, name) || name == "Type" || name == "Syntax" ||
        name == "Fn" || run.namedTypes.contains(name))
        throw std::invalid_argument("Duplicate type: " + name);
    const auto& symbol = context.create<I::TypeSymbol>(source(decl), name, run.module);
    if (decl.is<A::EnumDecl>()) {
        std::vector<std::string> names;
        std::set<std::string> seen;
        for (auto variant : decl.as<A::EnumDecl>().variants()) {
            if (!seen.insert(variant.name()).second)
                throw std::invalid_argument("Duplicate enum variant: " + variant.name());
            names.push_back(variant.name());
        }
        run.namedTypes.emplace(name, &context.create<I::EnumType>(source(decl), symbol, std::move(names)));
        return;
    }
    const auto& type = builder.types.record(symbol);
    run.namedTypes.emplace(name, &type);
    auto& ctor = run.callables[name];
    ctor.record = &type;
    run.exports.emplace(name, &ctor);
}

const I::ValueExpr* Translation::defaultValue(A::OptionalChild<A::Expr> syntax,
                                              const I::Type& type, const std::string& name) {
    if (!syntax) return nullptr;
    auto value = syntax.value();
    return located(value, [&]() -> const I::ValueExpr* {
        if (!value.is<A::IntLiteral>() && !value.is<A::WideIntLiteral>() && !value.is<A::FloatLiteral>() &&
            !value.is<A::BoolLiteral>() && !value.is<A::StringLiteral>() &&
            !value.is<A::NullLiteral>() && !(type.kind == I::TypeKind::Enum && value.is<A::MemberExpr>()))
            throw std::invalid_argument("Expected literal default: " + name);
        const auto& result = expected(value, type);
        if (&result.type != &type) throw std::invalid_argument("Default type mismatch: " + name);
        return &result;
    });
}

void Translation::prescan(A::Decl decl) {
    if (decl.is<A::StructDecl>()) {
        auto record = decl.as<A::StructDecl>();
        const auto& symbol = static_cast<const I::StructType&>(*run.namedTypes.at(record.name().name())).symbol;
        if (!record.body()) throw std::invalid_argument("Missing struct body: " + symbol.name);
        std::vector<const I::FieldSymbol*> fields;
        auto& ctor = run.callables.at(symbol.name);
        for (auto s : record.body().value().statements()) {
            auto field = s.as<A::VarDecl>();
            auto name = field.name().name();
            if (!field.type())
                throw std::invalid_argument("Expected explicitly typed field: " + name);
            auto syntax = field.type().value();
            const bool writable = !syntax.is<A::ConstType>();
            if (!writable) syntax = syntax.as<A::ConstType>().base();
            if (syntax.is<A::RefType>()) throw std::invalid_argument("Reference fields are unsupported");
            const auto& t = type(syntax);
            ctor.parameters.push_back({name, &t, defaultValue(field.initializer(), t, name)});
            fields.push_back(&context.create<I::FieldSymbol>(source(field), name, t, writable, &symbol));
        }
        builder.types.define(context.create<I::StructDecl>(source(record), symbol, std::move(fields)));
        return;
    }
    if (decl.is<A::MacroDecl>()) {
        auto macro = decl.as<A::MacroDecl>();
        auto name = macro.name().name();
        std::set<std::string> names;
        for (auto p : macro.parameters())
            if (!names.insert(p.name()).second)
                throw std::invalid_argument("Duplicate macro parameter: " + p.name());
        if (run.pass.macros.count(name) || !run.macros.emplace(name, macro).second)
            throw std::invalid_argument("Duplicate macro: " + name);
        return;
    }
    if (!decl.is<A::FunctionDecl>())
        throw std::invalid_argument("Unsupported declaration: " + decl.kind());
    auto fn = decl.as<A::FunctionDecl>();
    auto name = fn.name().name();
    auto modifiers = fn.modifiers();
    if (modifiers.size() > 1 || (!modifiers.empty() && modifiers.front().name() != "public"
                               && modifiers.front().name() != "private"))
        throw std::invalid_argument("Unsupported modifiers: " + name);
    I::Types params;
    auto [entry, inserted] = run.callables.try_emplace(name);
    if (!inserted || run.globals.contains(name)) throw std::invalid_argument("Duplicate function or constructor: " + name);
    auto& metadata = entry->second.parameters;
    std::set<std::string> names;
    for (auto p : fn.parameters()) {
        if (!names.insert(p.name().name()).second)
            throw std::invalid_argument("Duplicate parameter: " + p.name().name());
        auto syntax = p.type();
        if (syntax.is<A::ConstType>()) syntax = syntax.as<A::ConstType>().base();
        const auto& t = type(syntax);
        params.push_back(&t);
        auto name = p.name().name();
        auto mode = syntax.is<A::RefType>() ? syntax.as<A::RefType>().mode() : "";
        if (!mode.empty() && !p.type().is<A::RefType>())
            throw std::invalid_argument("Use ref T for a read-only reference");
        if (!mode.empty() && (p.defaultValue() || !fn.body()))
            throw std::invalid_argument("Reference parameters require a body and no default");
        metadata.push_back({name, &t, defaultValue(p.defaultValue(), t, name), mode});
    }
    const bool visible = modifiers.empty() || modifiers.front().name() == "public";
    if (fn.result().is<A::RefType>())
        throw std::invalid_argument("Returning a borrowed reference is not supported");
    const auto& result = type(fn.result());
    // Aggregate values retain the native Elite ABI. C callers use pointers.
    const bool scalar = !aggregate(&result) && !std::any_of(params.begin(), params.end(), aggregate);
    const auto cc = !fn.body() || (visible && scalar) ? I::Convention::C : I::Convention::Elite;
    const auto& sig = builder.types.function(std::move(params), result, cc);
    const auto& sym = context.create<I::FunctionSymbol>(source(fn), name, sig, run.module);
    entry->second.function = &sym;
    entry->second.definingUnit = &run;
    if (visible)
        run.exports.emplace(name, &entry->second);
}

void Translation::checkOwnership(const I::IRNode& node) {
    run.ownership.check(node, [&](const char* rule, int state, int slot) {
        auto& package = run.imported(rule, &Run::exports, "ownership rule", "ownership");
        auto fn = package.exports.at(rule)->function;
        if (!fn) throw std::invalid_argument("Expected ownership function");
        const auto& integer = builder.types.integer(32);
        I::Values args{&builder.integer(integer, state)};
        if (slot >= 0) args.push_back(&builder.integer(integer, slot));
        auto result = dynamic_cast<const I::IntegerConstant*>(&fold(builder.call(*fn, args)));
        if (!result || &result->type != &integer)
            throw std::invalid_argument("Ownership rule must return Int");
        return static_cast<int>(result->value);
    });
}

const I::FunctionDecl& Translation::define(A::FunctionDecl fn) {
    Translation body(run);
    body.function = run.callables.at(fn.name().name()).function;
    // A call from a constant can request a later definition before the module
    // walk reaches it. A null entry marks a body still being translated.
    auto [entry, fresh] = run.definitions.emplace(body.function, nullptr);
    if (!fresh) {
        if (!entry->second) throw std::invalid_argument("Cyclic compile-time dependency: " + fn.name().name());
        return *entry->second;
    }
    body.localOwner = body.function;
    I::Parameters params;
    for (auto p : fn.parameters()) {
        auto name = p.name().name();
        const auto& type = *body.function->signature.parameters.at(params.size());
        const auto& sym = context.create<I::ParameterSymbol>(source(p), name, type, false,
                                                             body.function);
        if (!body.symbols.emplace(name, &sym).second)
            throw std::invalid_argument("Duplicate parameter: " + name);
        if (p.type().is<A::RefType>()) run.ownership.references.insert(&sym);
        params.push_back(&sym);
    }
    const I::BlockStmt* code = nullptr;
    if (fn.body()) {
        auto block = fn.body().value();
        SourceScope scope(body.builder, block);
        code = &body.block(block.statements());
        if (run.qualifiers.contains("ownership")) body.checkOwnership(*code);
    }
    entry->second = &context.create<I::FunctionDecl>(source(fn), *body.function, std::move(params), code,
                                                    run.exports.contains(body.function->name));
    return *entry->second;
}

const I::Module& IRTranslate::translate(I::IRContext& ctx, A::Module root, std::string name) const {
    return module(ctx, root.declarations(), std::move(name));
}

const I::Module& IRTranslate::translate(I::IRContext& ctx, A::Program root, std::string name) const {
    std::vector<A::Decl> declarations;
    for (auto s : root.statements()) declarations.emplace_back(s.node());
    return module(ctx, declarations, std::move(name));
}

const I::Module& IRTranslate::module(I::IRContext& ctx, const std::vector<A::Decl>& declarations,
                                     std::string name) const {
    const auto& symbol = ctx.create<I::ModuleSymbol>({}, std::move(name));
    Translation::Run run(*this, ctx, &symbol);
    Translation t(run);
    for (auto d : declarations)
        if (d.is<A::ImportDecl>()) throw std::invalid_argument("Missing package loader for " + d.as<A::ImportDecl>().path());
    return t.lowerModule(declarations);
}

const I::Module& Translation::lowerModule(const std::vector<A::Decl>& declarations) {
    auto& t = *this;
    for (auto d : declarations)
        if (d.is<A::StructDecl>() || d.is<A::EnumDecl>()) located(d, [&] { t.declareType(d); });
    // Register generators before resolving any dependent signatures.
    for (auto d : declarations) {
        if (!d.is<A::FunctionDecl>()) continue;
        auto fn = d.as<A::FunctionDecl>();
        auto name = fn.name().name();
        bool generatesFunction = fn.result().is<A::ApplyType>() &&
            fn.result().as<A::ApplyType>().name() == "Fn" &&
            std::ranges::any_of(fn.parameters(), [](auto p) { return metaType(p.type(), false); });
        if (!generatesFunction && !metaType(fn.result(), false) && !metaType(fn.result(), true)) continue;
        if (!fn.body() || !fn.modifiers().empty() || !run.generators.emplace(name, fn).second)
            throw std::invalid_argument("Invalid compile-time function: " + name);
    }
    for (auto d : declarations) {
        if (d.is<A::ConstDecl>()) {
            auto decl = d.as<A::ConstDecl>();
            auto name = decl.name().name();
            if (run.globals.contains(name) || run.callables.contains(name) || run.namedTypes.contains(name)
                || run.generators.contains(name) || !run.pending.emplace(name, decl).second)
                throw std::invalid_argument("Duplicate constant: " + name);
        }
    }
    for (auto d : declarations) {
        if (d.is<A::ImportDecl>() || d.is<A::EnumDecl>() || d.is<A::ConstDecl>()) continue;
        if (d.is<A::VarDecl>()) {
            located(d, [&] {
                auto decl = d.as<A::VarDecl>();
                auto name = decl.name().name();
                if (run.globals.contains(name) || run.pending.contains(name) || run.callables.contains(name) ||
                    run.generators.contains(name) || run.namedTypes.contains(name))
                    throw std::invalid_argument("Duplicate declaration: " + name);
                if (!bindConstant(decl))
                    throw std::invalid_argument("Expected file-level compile-time value: " + name);
                run.globals.emplace(name, std::get<Meta>(symbols.extract(name).mapped()));
            });
            continue;
        }
        if (d.is<A::FunctionDecl>()) {
            auto fn = d.as<A::FunctionDecl>();
            auto it = run.generators.find(fn.name().name());
            if (it != run.generators.end()) {
                if (it->second.node() != fn.node()) throw std::invalid_argument("Duplicate function: " + it->first);
                continue;
            }
        }
        located(d, [&] { t.prescan(d); });
        if (d.is<A::FunctionDecl>()) {
            auto fn = d.as<A::FunctionDecl>();
            run.sources.emplace(run.callables.at(fn.name().name()).function, fn);
        }
    }

    for (auto& [name, decl] : run.pending) {
        if (run.callables.contains(name)) throw std::invalid_argument("Duplicate constant: " + name);
        if (!run.globals.contains(name)) located(decl, [&] { t.read(decl.name()); });
    }

    // A cycle consisting entirely of by-value fields has no finite layout.
    std::set<const I::TypeSymbol*> active, complete;
    auto visit = [&](auto& self, const I::TypeSymbol* record) -> void {
        if (complete.count(record)) return;
        if (!active.insert(record).second)
            throw std::invalid_argument("Recursive value field in " + record->name);
        for (auto field : builder.types.definition(builder.types.record(*record)).fields) {
            auto member = &field->type;
            while (auto array = dynamic_cast<const I::ArrayType*>(member))
                member = &array->element;
            if (auto nested = dynamic_cast<const I::StructType*>(member))
                self(self, &nested->symbol);
        }
        active.erase(record);
        complete.insert(record);
    };
    I::Declarations members;
    for (auto d : declarations) {
        if (d.is<A::EnumDecl>()) {
            auto type = run.namedTypes.at(d.as<A::EnumDecl>().name().name());
            members.push_back(&context.create<I::EnumDecl>(source(d), static_cast<const I::EnumType&>(*type)));
        } else if (d.is<A::StructDecl>()) {
            const auto& record = static_cast<const I::StructType&>(*run.namedTypes.at(d.as<A::StructDecl>().name().name())).symbol;
            located(d, [&] { visit(visit, &record); });
            members.push_back(&builder.types.definition(builder.types.record(record)));
        } else if (d.is<A::FunctionDecl>()) {
            if (run.generators.contains(d.as<A::FunctionDecl>().name().name())) continue;
            located(d, [&] { members.push_back(&t.define(d.as<A::FunctionDecl>())); });
        }
    }
    members.insert(members.end(), run.generated.begin(), run.generated.end());
    return context.create<I::Module>({}, *run.module, std::move(members));
}

IRTranslate::Modules IRTranslate::translatePackage(I::IRContext& ctx, const std::string& entry,
                                                 const Loader& load) const {
    return translateUnits(ctx, {entry}, load, [](const auto&, const auto& path) { return Units{path}; });
}

IRTranslate::Modules IRTranslate::translateUnits(I::IRContext& ctx, const Units& entries,
                                               const Loader& load, const Resolver& resolve) const {
    Modules modules;
    std::map<std::string, Translation::Run> scopes;
    std::vector<std::string> stack;
    std::function<void(const std::string&)> visit = [&](const std::string& name) {
        if (modules.contains(name)) return;
        if (scopes.contains(name)) {
            std::string chain;
            for (const auto& item : stack) chain += item + " -> ";
            throw std::invalid_argument("Import cycle: " + chain + name);
        }
        stack.push_back(name);
        auto root = A::Syntax(load(name));
        std::vector<A::Decl> declarations;
        if (root.is<A::Module>()) declarations = root.as<A::Module>().declarations();
        else {
            for (auto stmt : root.as<A::Program>().statements())
                declarations.emplace_back(stmt.node());
        }

        const auto& symbol = ctx.create<I::ModuleSymbol>({}, name);
        auto& run = scopes.try_emplace(name, *this, ctx, &symbol).first->second;
        Translation t(run);

        // Only expose declarations owned by direct dependencies.
        for (auto d : declarations) {
            if (!d.is<A::ImportDecl>()) continue;
            auto path = d.as<A::ImportDecl>().path();
            if (run.qualifiers.contains(path)) continue;
            auto& targets = run.qualifiers[path];
            for (const auto& unit : resolve(name, path)) {
                visit(unit);
                targets.insert(unit);
                run.imports.emplace(unit, &scopes.at(unit));
            }
            if (targets.empty()) throw std::invalid_argument("Empty import: " + path);
        }
        try {
            modules.emplace(name, &t.lowerModule(declarations));
        } catch (const std::invalid_argument& error) {
            throw std::invalid_argument(name + ": " + error.what());
        }
        stack.pop_back();
    };
    for (const auto& entry : entries) visit(entry);
    return modules;
}

const I::Module& IRTranslate::translateMain(I::IRContext& ctx, A::Program program) const {
    const auto& owner = ctx.create<I::ModuleSymbol>({}, "Elite");
    Translation::Run run(*this, ctx, &owner);
    Translation t(run);
    const auto& integer = t.builder.types.integer(32);
    const auto& sig = t.builder.types.function({}, integer, I::Convention::C);
    const auto& main = ctx.create<I::FunctionSymbol>({}, "main", sig, &owner);
    t.function = t.localOwner = &main;
    auto items = program.statements();
    for (auto s : items)
        if (s.is<A::MacroDecl>()) t.prescan(s.as<A::MacroDecl>());
    std::vector<A::Stmt> itemsToLower;
    for (auto s : items)
        if (!s.is<A::MacroDecl>()) itemsToLower.push_back(s);
    const auto& body = t.block(itemsToLower);
    auto code = body.statements;
    code.push_back(&ctx.create<I::ReturnStmt>({}, main, &t.builder.integer(integer, 0), body.onFallthrough));
    const auto& block = ctx.create<I::BlockStmt>({}, std::move(code));
    const auto& fn = ctx.create<I::FunctionDecl>({}, main, I::Parameters{}, &block);
    return ctx.create<I::Module>({}, owner, I::Declarations{&fn});
}

const I::BlockStmt& IRTranslate::translate(I::IRContext& ctx, A::Program program) const {
    Translation::Run run(*this, ctx);
    Translation t(run);
    std::vector<A::Stmt> code;
    for (auto s : program.statements()) {
        if (s.is<A::MacroDecl>()) t.prescan(s.as<A::MacroDecl>());
        else code.push_back(s);
    }
    return t.block(code);
}

const I::ValueExpr& IRTranslate::translate(I::IRContext& ctx, A::Expr e) const {
    Translation::Run run(*this, ctx);
    return Translation(run).expression(e);
}

template<class RuleMap, class Node>
static decltype(auto) dispatch(Translation& t, const RuleMap& rules, Node node) {
    SourceScope scope(t.builder, node);
    return located(node, [&]() -> decltype(auto) {
        auto it = rules.find(node.kind());
        if (it == rules.end()) throw std::invalid_argument("Missing translation rule: " + node.kind());
        const auto& result = it->second(t, node);
        t.context.check(result);
        return result;
    });
}

const I::ValueExpr& Translation::expression(A::Expr e) {
    return located(e, [&]() -> const I::ValueExpr& {
        if (auto value = reflect(e)) {
            if (auto scalar = std::get_if<const I::ConstantExpr*>(&*value)) return **scalar;
            throw std::invalid_argument("Reflection result requires a compile-time context");
        }
        return dispatch(*this, run.pass.expressions, e);
    });
}

const I::Stmt& Translation::statement(A::Stmt s) {
    return dispatch(*this, run.pass.statements, s);
}

I::Cleanups Translation::cleanups(bool loopExit) const {
    I::Cleanups actions;
    for (auto scope = this; scope; scope = scope->parent) {
        if (loopExit && scope->loop != loop) break;
        actions.insert(actions.end(), scope->registered.rbegin(), scope->registered.rend());
    }
    return actions;
}

const I::Stmt& Translation::branch(A::Stmt item) {
    Translation scope(run, this);
    if (item.is<A::DeferStmt>()) return scope.block({item});
    return scope.statement(item);
}

const I::BlockStmt& Translation::block(const std::vector<A::Stmt>& items) {
    I::Statements stmts;
    for (auto item : items) {
        if (item.is<A::ConstDecl>()) {
            auto decl = item.as<A::ConstDecl>();
            auto name = decl.name().name();
            located(item, [&] {
                if (symbols.contains(name) || !symbols.emplace(name, Meta{&scalar(decl)}).second)
                    throw std::invalid_argument("Duplicate constant: " + name);
            });
            continue;
        }
        if (item.is<A::VarDecl>() && located(item, [&] { return bindConstant(item.as<A::VarDecl>()); }))
            continue;
        const auto& lowered = statement(item);
        stmts.push_back(&lowered);
        // Snapshot only after registration. Earlier exits must not run this action.
        if (auto cleanup = dynamic_cast<const I::CleanupStmt*>(&lowered))
            registered.push_back(cleanup);
    }
    I::Cleanups normal(registered.rbegin(), registered.rend());
    return context.create<I::BlockStmt>(builder.source(), std::move(stmts), std::move(normal));
}

static std::pair<std::string, std::string> qualifiedName(A::MemberExpr member) {
    auto path = member.object();
    std::string suffix;
    while (path.is<A::MemberExpr>()) {
        auto part = path.as<A::MemberExpr>();
        suffix = "." + part.member().name() + suffix;
        path = part.object();
    }
    return {identifier(path) + suffix, member.member().name()};
}

const I::Type& Translation::reflectionTarget(A::Expr expr) {
    if (auto value = evaluate(expr)) {
        if (auto type = std::get_if<const I::Type*>(&*value)) return **type;
        throw std::invalid_argument("Expected a compile-time Type");
    }
    if (expr.is<A::MemberExpr>()) {
        auto [package, name] = qualifiedName(expr.as<A::MemberExpr>());
        return *run.imported(name, &Run::namedTypes, "type", package).namedTypes.at(name);
    }
    if (expr.is<A::Identifier>()) {
        auto name = identifier(expr);
        if (lookup(name) || run.globals.contains(name) || run.pending.contains(name))
            throw std::invalid_argument("Expected a type, use typeOf(" + name + ") for a value");
        return *run.imported(name, &Run::namedTypes, "type").namedTypes.at(name);
    }
    throw std::invalid_argument("Expected a compile-time Type");
}

const Translation::Callable& Translation::lookupCallee(A::Expr callee) {
    if (callee.is<A::MemberExpr>()) {
        auto [package, name] = qualifiedName(callee.as<A::MemberExpr>());
        return *run.imported(name, &Run::exports, "function", package).exports.at(name);
    }
    auto name = identifier(callee);
    if (auto binding = lookup(name)) {
        if (auto arg = std::get_if<Argument>(binding))
            return arg->caller.lookupCallee(arg->syntax);
        throw std::invalid_argument("Not callable: " + name);
    }
    if (auto local = run.callables.find(name); local != run.callables.end()) return local->second;
    return *run.imported(name, &Run::exports, "function").exports.at(name);
}

const I::ValueExpr& Translation::call(A::CallExpr syntax) {
    auto callee = syntax.callee();
    auto convert = [&](const Meta& target, A::Expr operand) -> const I::ValueExpr& {
        auto type = std::get_if<const I::Type*>(&target);
        if (!type) throw std::invalid_argument("Expected Type as conversion target");
        if (operand.is<A::IntLiteral>() || operand.is<A::WideIntLiteral>() || operand.is<A::FloatLiteral>() ||
            operand.is<A::UnaryExpr>()) {
            const auto& value = expected(operand, **type);
            if (&value.type == *type && (value.type.kind == I::TypeKind::Integer || value.type.kind == I::TypeKind::Float))
                return value;
            return builder.numericCast(value, **type);
        }
        return builder.numericCast(expression(operand), **type);
    };
    // Resolve a computed callee once, including type and function generators.
    const I::ValueExpr* generated = nullptr;
    if (auto value = evaluate(callee); value &&
        !(callee.is<A::Identifier>() && run.namedTypes.contains(identifier(callee)))) {
        if (auto fn = std::get_if<const I::FunctionSymbol*>(&*value)) {
            generated = &context.create<I::FunctionRefExpr>(source(callee), **fn);
        } else {
            auto args = syntax.arguments();
            if (args.size() != 1) throw std::invalid_argument("Type conversion expects one argument");
            return convert(*value, args.front());
        }
    }
    bool indirect = !callee.is<A::Identifier>() && !callee.is<A::MemberExpr>();
    if (callee.is<A::Identifier>()) {
        auto name = identifier(callee);
        indirect = lookup(name) || run.globals.contains(name) || run.pending.contains(name);
        if ((name == "cast" || name == "eval") && !shadowsBuiltin(name)) {
            auto args = syntax.arguments();
            if (name == "eval") {
                if (args.size() != 1 || args.front().is<A::NamedArg>())
                    throw std::invalid_argument("Expected eval(expression)");
                return fold(expression(args.front()));
            }
            if (args.size() != 2) throw std::invalid_argument("Expected cast(Type, value)");
            auto type = evaluate(args.front());
            if (!type) throw std::invalid_argument("Expected compile-time Type as first argument to cast");
            return convert(*type, args.back());
        }
        if (!indirect && run.generators.contains(name)) {
            auto value = evaluate(syntax);
            if (auto fn = std::get_if<const I::FunctionSymbol*>(&value.value()))
                return context.create<I::FunctionRefExpr>(source(syntax), **fn);
            throw std::invalid_argument("Compile-time result in runtime position: " + name);
        }
    }
    if (indirect) {
        const auto& target = generated ? *generated : expression(callee);
        auto signature = dynamic_cast<const I::FunctionType*>(&target.type);
        if (!signature) throw std::invalid_argument("Not callable");
        auto actual = syntax.arguments();
        if (actual.size() != signature->parameters.size()) throw std::invalid_argument("Wrong argument count");
        I::Values args;
        for (size_t i = 0; i < actual.size(); ++i)
            args.push_back(&checkedExpression(actual[i], *signature->parameters[i]));
        return context.create<I::IndirectCallExpr>(source(syntax), target, std::move(args));
    }
    return apply(lookupCallee(syntax.callee()), syntax.arguments());
}

static std::string borrowMode(A::Expr expr) {
    if (!expr.is<A::UnaryExpr>()) return {};
    auto op = expr.as<A::UnaryExpr>().op();
    return op == "ref" || op == "mut ref" ? op : "";
}

const I::ValueExpr& Translation::borrow(A::Expr expr) {
    auto mode = borrowMode(expr);
    const auto& place = this->place(expr.as<A::UnaryExpr>().operand());
    if (mode == "mut ref" && !place.writable)
        throw std::invalid_argument("Cannot mutably borrow read-only storage");
    return context.create<I::AddressOfExpr>(source(expr), builder.types.pointer(place.type, mode == "mut ref"), place);
}

const I::ValueExpr& Translation::apply(const Callable& target, const std::vector<A::Expr>& arguments) {
    const auto& params = target.parameters;
    const auto& name = target.record ? target.record->symbol.name : target.function->name;
    auto invoke = [&](I::Values args) -> const I::ValueExpr& {
        if (target.record) return builder.construct(*target.record, std::move(args));
        return builder.call(*target.function, std::move(args));
    };
    const bool checked = run.qualifiers.contains("ownership");
    bool implicitBorrow = false;
    I::Values values(params.size());
    std::vector<std::size_t> order;
    bool named = false;
    for (auto arg : arguments) {
        std::size_t index = order.size();
        if (arg.is<A::NamedArg>()) {
            named = true;
            auto keyword = arg.as<A::NamedArg>();
            auto it = std::find_if(params.begin(), params.end(), [&](const auto& p) {
                return p.name == keyword.name();
            });
            if (it == params.end()) throw std::invalid_argument("Unknown parameter: " + keyword.name());
            index = it - params.begin();
            arg = keyword.value();
        } else if (named) {
            throw std::invalid_argument("Positional argument after named argument");
        }
        if (index >= params.size()) throw std::invalid_argument("Too many arguments: " + name);
        if (values[index]) throw std::invalid_argument("Duplicate argument: " + params[index].name);
        auto mode = borrowMode(arg);
        const auto& param = params[index];
        if (!checked && !param.mode.empty()) {
            // A plain caller has no reference syntax. The signature selects the
            // access mode. Preserve the identity of the original place.
            const auto& pointer = dynamic_cast<const I::PointerType&>(*param.type);
            const auto& value = checkedExpression(arg, pointer.element);
            auto load = dynamic_cast<const I::LoadExpr*>(&value);
            if (pointer.writable && (!load || !load->place.writable))
                throw std::invalid_argument("Expected writable storage for mut ref " + param.name);
            const I::PlaceExpr& place = load ? load->place :
                context.create<I::MaterializeExpr>(source(arg), value);
            values[index] = &context.create<I::AddressOfExpr>(source(arg),
                builder.types.pointer(place.type, pointer.writable), place);
            implicitBorrow = true;
        } else {
            if (checked && !mode.empty() && param.mode.empty() && target.definingUnit &&
                !target.definingUnit->qualifiers.contains("ownership") &&
                param.type->kind == I::TypeKind::Pointer) {
                // A legacy pointer has no lifetime promise. Only adapt it if
                // its definition uses the argument solely through dereference.
                auto definition = target.definingUnit->definitions.at(target.function);
                if (!definition || !definition->body)
                    throw std::invalid_argument("Cannot verify pointer lifetime for " + name);
                try {
                    target.definingUnit->ownership.verifyPointer(*definition->body, *definition->parameters.at(index));
                } catch (const OwnershipError& error) {
                    throw LocatedError(arg.node()->source, std::string(error.what()) + " in " +
                                       target.definingUnit->module->name + ":" + std::to_string(error.at.line));
                }
            } else if (mode != param.mode) {
                throw std::invalid_argument("Borrow mode mismatch for " + param.name +
                                            (param.mode.empty() ? "" : ": expected " + param.mode));
            }
            values[index] = mode.empty() ? &checkedExpression(arg, *param.type) : &borrow(arg);
        }
        order.push_back(index);
    }
    for (std::size_t i = 0; i < params.size(); ++i) {
        if (!values[i]) values[i] = params[i].fallback;
        if (!values[i]) throw std::invalid_argument("Missing argument: " + params[i].name);
        if (&values[i]->type != params[i].type)
            throw std::invalid_argument("Argument type mismatch: " + params[i].name);
    }
    auto finish = [&](const I::ValueExpr& result) -> const I::ValueExpr& {
        // Check only this call with the defining unit's Elite rules. No
        // transitive import or change to the rest of the caller's semantics.
        if (implicitBorrow) Translation(*target.definingUnit).checkOwnership(result);
        return result;
    };
    if (std::is_sorted(order.begin(), order.end())) return finish(invoke(std::move(values)));

    // Bind explicit arguments in lexical order before placing them in signature order.
    auto original = values;
    std::vector<const I::LocalSymbol*> temps;
    for (auto i : order) {
        const auto& temp = context.create<I::LocalSymbol>(values[i]->origin, params[i].name,
                                                          values[i]->type, false, localOwner);
        temps.push_back(&temp);
        values[i] = &builder.load(builder.local(temp));
    }
    const I::ValueExpr* result = &invoke(std::move(values));
    for (std::size_t i = order.size(); i-- > 0;)
        result = &builder.let(*temps[i], *original[order[i]], *result);
    return finish(*result);
}

const I::ValueExpr& Translation::expected(A::Expr e, const I::Type& target) {
    auto literal = e;
    bool negative = false;
    if (e.is<A::UnaryExpr>()) {
        auto unary = e.as<A::UnaryExpr>();
        negative = unary.op() == "-";
        if (negative || unary.op() == "+") literal = unary.operand();
    }
    if (auto integer = dynamic_cast<const I::IntegerType*>(&target)) {
        SourceScope scope(builder, e);
        if (literal.is<A::IntLiteral>()) {
            auto n = literal.as<A::IntLiteral>().value();
            if (negative && n == INT64_MIN) throw std::invalid_argument("Integer literal out of range");
            return builder.integer(*integer, negative ? -n : n);
        }
        if (literal.is<A::WideIntLiteral>()) {
            auto text = literal.as<A::WideIntLiteral>().spelling();
            std::uint64_t n;
            auto end = text.data() + text.size();
            auto parsed = std::from_chars(text.data(), end, n);
            if (parsed.ec == std::errc{} && parsed.ptr == end && integer->bits == 64) {
                if (!negative && !integer->isSigned)
                    return context.create<I::UnsignedConstant>(source(e), target, n);
                if (negative && integer->isSigned && n == (std::uint64_t{1} << 63))
                    return builder.integer(*integer, INT64_MIN);
            }
            throw std::invalid_argument("Integer literal out of range");
        }
    }
    if (literal.is<A::FloatLiteral>() && target.kind == I::TypeKind::Float) {
        auto text = literal.as<A::FloatLiteral>().spelling();
        auto parse = [&](auto value) -> double {
            auto end = text.data() + text.size();
            auto parsed = std::from_chars(text.data(), end, value);
            if (parsed.ec != std::errc{} || parsed.ptr != end || !std::isfinite(value))
                throw std::invalid_argument("Float literal out of range: " + text);
            return negative ? -value : value;
        };
        auto n = static_cast<const I::FloatType&>(target).bits == 32 ? parse(0.0f) : parse(0.0);
        return context.create<I::FloatConstant>(source(e), target, n);
    }
    if (e.is<A::NullLiteral>() && target.kind == I::TypeKind::Pointer)
        return context.create<I::NullConstant>(source(e), target);
    if (e.is<A::ListNode>()) {
        if (auto array = dynamic_cast<const I::ArrayType*>(&target)) {
            I::Values elements;
            auto collect = [&](auto& self, A::ListNode list, size_t axis) -> void {
                auto items = list.items();
                if (items.size() != array->shape[axis])
                    throw std::invalid_argument("Array length mismatch");
                for (auto item : items) {
                    if (axis + 1 < array->shape.size()) {
                        if (!item.is<A::ListNode>()) throw std::invalid_argument("Expected nested array");
                        self(self, item.as<A::ListNode>(), axis + 1);
                    } else {
                        const auto& element = checkedExpression(A::Expr(item.node()), array->element);
                        if (&element.type != &array->element)
                            throw std::invalid_argument("Array element type mismatch");
                        elements.push_back(&element);
                    }
                }
            };
            collect(collect, e.as<A::ListNode>(), 0);
            return context.create<I::ArrayExpr>(source(e), target, std::move(elements));
        }
    }
    return expression(e);
}

const I::PlaceExpr& Translation::projectionBase(A::Expr e) {
    if (e.is<A::Identifier>() || e.is<A::MemberExpr>() || e.is<A::IndexExpr>() ||
        (e.is<A::UnaryExpr>() && e.as<A::UnaryExpr>().op() == "*"))
        return place(e);
    return context.create<I::MaterializeExpr>(source(e), expression(e));
}

const I::PlaceExpr& Translation::place(A::Expr e) {
    SourceScope scopeOrigin(builder, e);
    auto dereference = [&](const I::ValueExpr& value) -> const I::PlaceExpr& {
        auto ptr = dynamic_cast<const I::PointerType*>(&value.type);
        if (!ptr || ptr->element.kind == I::TypeKind::Void)
            throw std::invalid_argument("Expected pointer to a value");
        return context.create<I::DereferenceExpr>(source(e), ptr->element, ptr->writable, value);
    };
    if (e.is<A::UnaryExpr>() && e.as<A::UnaryExpr>().op() == "*")
        return dereference(expression(e.as<A::UnaryExpr>().operand()));
    if (e.is<A::MemberExpr>()) {
        auto member = e.as<A::MemberExpr>();
        const auto& object = projectionBase(member.object());
        const auto& base = object.type.kind == I::TypeKind::Pointer ? dereference(builder.load(object)) : object;
        return located(member.member(), [&]() -> const I::PlaceExpr& {
            return builder.field(base, member.member().name());
        });
    }
    if (e.is<A::IndexExpr>()) {
        auto subscript = e.as<A::IndexExpr>();
        const auto* base = &projectionBase(subscript.object());
        if (auto array = dynamic_cast<const I::ArrayType*>(&base->type);
            (array && array->shape.size() > 1) || base->type.kind == I::TypeKind::HeapArray) {
            I::Values coordinates;
            for (auto index : subscript.indices()) coordinates.push_back(&expression(index));
            return builder.index(*base, std::move(coordinates));
        }
        for (auto index : subscript.indices()) {
            const auto& value = expression(index);
            base = &builder.index(*base, value);
        }
        return *base;
    }
    auto name = identifier(e);
    for (auto scope = this; scope; scope = scope->parent) {
        auto it = scope->symbols.find(name);
        if (it != scope->symbols.end()) {
            auto& binding = it->second;
            if (auto variable = std::get_if<const I::VariableSymbol*>(&binding)) {
                const I::PlaceExpr* storage;
                if (auto p = dynamic_cast<const I::ParameterSymbol*>(*variable))
                    storage = &context.create<I::ParameterRefExpr>(source(e), *p);
                else storage = &builder.local(dynamic_cast<const I::LocalSymbol&>(**variable));
                if (run.ownership.references.contains(*variable))
                    return dereference(builder.load(*storage));
                return *storage;
            }
            if (auto arg = std::get_if<Argument>(&binding))
                return arg->caller.place(arg->syntax);
            throw std::invalid_argument("Not writable: " + name);
        }
        if (scope->lambdaFrame) {
            // Resolve through each enclosing lambda, forwarding transitive captures.
            const auto& outer = scope->parent->place(e);
            const auto& binding = context.create<I::ParameterSymbol>(source(e), name, outer.type,
                                                                      false, scope->function);
            scope->symbols.emplace(name, &binding);
            scope->captures.push_back(&binding);
            scope->snapshots.push_back(&scope->parent->builder.load(outer));
            return context.create<I::ParameterRefExpr>(source(e), binding);
        }
    }
    if (run.pending.contains(name)) throw std::invalid_argument("Not writable: " + name);
    throw std::invalid_argument("Unbound variable: " + name);
}

const I::ValueExpr& Translation::read(A::Identifier id) {
    if (auto binding = lookup(id.name())) {
        if (std::holds_alternative<const I::VariableSymbol*>(*binding)) return builder.load(place(id));
        if (auto arg = std::get_if<Argument>(binding))
            return arg->caller.expression(arg->syntax);
    }
    if (auto value = constant(id.name())) {
        if (auto scalar = std::get_if<const I::ConstantExpr*>(value)) return **scalar;
        if (auto fn = std::get_if<const I::FunctionSymbol*>(value))
            return context.create<I::FunctionRefExpr>(source(id), **fn);
        throw std::invalid_argument("Compile-time value in runtime position: " + id.name());
    }
    if (auto it = run.pending.find(id.name()); it != run.pending.end()) {
        if (!run.evaluating.insert(id.name()).second)
            throw std::invalid_argument("Cyclic constant: " + id.name());
        Translation global(run);
        const auto& result = global.scalar(it->second);
        run.evaluating.erase(id.name());
        run.globals.emplace(id.name(), &result);
        return result;
    }
    if (run.callables.contains(id.name()) || std::any_of(run.imports.begin(), run.imports.end(),
            [&](const auto& dep) { return dep.second->exports.contains(id.name()); }))
        if (auto fn = lookupCallee(id).function)
            return context.create<I::FunctionRefExpr>(source(id), *fn);
    return builder.load(place(id));
}

// Macro bodies end in a result expression or a template return. Bind syntax lazily
// so unused arguments disappear and spliced names retain the caller's scope.
const I::ValueExpr& Translation::expand(A::MacroCall call) {
    auto name = identifier(call.callee());
    if (run.depth >= 64 || !run.remaining)
        throw std::invalid_argument("Macro expansion limit: " + name);
    --run.remaining;
    ++run.depth;
    struct Guard { unsigned& depth; ~Guard() { --depth; } } guard{run.depth};

    auto native = run.pass.macros.find(name);
    if (native != run.pass.macros.end()) return native->second(*this, call);
    auto& origin = run.macros.contains(name) ? run : run.imported(name, &Run::macros, "macro");
    auto& macro = origin.macros.at(name);
    auto params = macro.parameters();
    auto args = call.arguments();
    if (call.body() || params.size() != args.size())
        throw std::invalid_argument("Macro argument mismatch: " + name);

    Translation frame(origin);
    // Generated locals belong to the enclosing function without capturing its scope.
    frame.localOwner = localOwner;
    for (std::size_t i = 0; i < params.size(); ++i)
        frame.symbols.emplace(params[i].name(), Argument{*this, args[i]});
    auto items = macro.body().statements();
    if (items.empty()) throw std::invalid_argument("Empty macro: " + name);
    auto last = items.back();
    items.pop_back();
    auto result = [&]() -> A::Expr {
        if (last.is<A::ExprStmt>()) return last.as<A::ExprStmt>().expression();
        if (last.is<A::ReturnStmt>() && last.as<A::ReturnStmt>().value())
            return last.as<A::ReturnStmt>().value().value();
        throw std::invalid_argument("Expected macro result: " + name);
    }();
    if (result.is<A::QuoteExpr>()) result = A::Expr(result.as<A::QuoteExpr>().fragment().node());
    if (items.empty()) return frame.expression(result);
    const auto& body = frame.block(items);
    return context.create<I::BlockExpr>(source(call), body, frame.expression(result));
}

void IRTranslate::onExpr(std::string kind, ExprRule rule) {
    if (!rule) throw std::invalid_argument("Empty expression rule");
    expressions[std::move(kind)] = std::move(rule);
}

void IRTranslate::onStmt(std::string kind, StmtRule rule) {
    if (!rule) throw std::invalid_argument("Empty statement rule");
    statements[std::move(kind)] = std::move(rule);
}

void IRTranslate::onMacro(std::string name, Macro rule) {
    if (!rule) throw std::invalid_argument("Empty macro rule");
    macros[std::move(name)] = std::move(rule);
}

const I::ValueExpr& Translation::binary(A::Expr e) {
    static const std::map<std::string, I::BinaryOp> arithmetic = {
        {"+", I::BinaryOp::Add}, {"-", I::BinaryOp::Subtract}, {"*", I::BinaryOp::Multiply},
        {"/", I::BinaryOp::Divide}, {"%", I::BinaryOp::Remainder}, {"&", I::BinaryOp::BitAnd},
        {"|", I::BinaryOp::BitOr}, {"^", I::BinaryOp::BitXor}, {"<<", I::BinaryOp::ShiftLeft},
        {">>", I::BinaryOp::ShiftRight}
    };
    static const std::map<std::string, I::CompareOp> comparisons = {
        {"==", I::CompareOp::Equal}, {"!=", I::CompareOp::NotEqual}, {"<", I::CompareOp::Less},
        {"<=", I::CompareOp::LessEqual}, {">", I::CompareOp::Greater}, {">=", I::CompareOp::GreaterEqual}
    };
    auto x = e.as<A::BinaryExpr>();
    // A literal can adopt the other operand's numeric type without changing
    // the evaluation order of any effectful expressions.
    auto literal = [](A::Expr expr) {
        if (expr.is<A::UnaryExpr>() && expr.as<A::UnaryExpr>().op() == "-")
            expr = expr.as<A::UnaryExpr>().operand();
        return expr.is<A::IntLiteral>() || expr.is<A::WideIntLiteral>() || expr.is<A::FloatLiteral>();
    };
    bool rightFirst = literal(x.left()) && !literal(x.right());
    const auto& first = expression(rightFirst ? x.right() : x.left());
    const auto& second = expected(rightFirst ? x.left() : x.right(), first.type);
    const auto& left = rightFirst ? second : first;
    const auto& right = rightFirst ? first : second;
    auto op = x.op();
    auto arith = arithmetic.find(op);
    if (arith != arithmetic.end()) return builder.binary(arith->second, left, right);
    const auto& boolean = builder.types.primitive(I::TypeKind::Bool);
    if (&left.type == &boolean && &right.type == &boolean && (op == "&&" || op == "||"))
        return context.create<I::LogicalExpr>(builder.source(), boolean,
            op == "&&" ? I::LogicalOp::And : I::LogicalOp::Or, left, right);
    auto cmp = comparisons.find(op);
    if (cmp != comparisons.end() && &left.type == &right.type &&
        (left.type.kind == I::TypeKind::Integer || left.type.kind == I::TypeKind::Float ||
         ((&left.type == &boolean || left.type.kind == I::TypeKind::Enum) && (op == "==" || op == "!="))))
        return context.create<I::CompareExpr>(builder.source(), boolean, cmp->second, left, right);
    throw std::invalid_argument("Unsupported binary operation or operand types: " + op);
}

const I::ValueExpr* Translation::enumValue(A::MemberExpr member) {
    auto path = member.object();
    std::string suffix;
    while (path.is<A::MemberExpr>()) {
        auto part = path.as<A::MemberExpr>();
        suffix = "." + part.member().name() + suffix;
        path = part.object();
    }
    if (!path.is<A::Identifier>()) return nullptr;
    auto root = identifier(path);
    if (lookup(root) || run.pending.contains(root) || run.globals.contains(root)) return nullptr;

    auto full = root + suffix;
    auto dot = full.rfind('.');
    auto name = full.substr(dot + 1);
    const I::Type* type = nullptr;
    if (dot != std::string::npos) {
        auto package = full.substr(0, dot);
        if (!run.qualifiers.contains(package)) return nullptr;
        type = run.imported(name, &Run::namedTypes, "type", package).namedTypes.at(name);
    } else if (run.namedTypes.contains(name)) {
        type = run.namedTypes.at(name);
    } else {
        for (auto& [_, dep] : run.imports)
            if (dep->namedTypes.contains(name)) {
                type = run.imported(name, &Run::namedTypes, "type").namedTypes.at(name);
                break;
            }
    }
    auto enumeration = dynamic_cast<const I::EnumType*>(type);
    if (!enumeration) return nullptr;
    const auto& names = enumeration->variants;
    auto it = std::find(names.begin(), names.end(), member.member().name());
    if (it == names.end()) throw std::invalid_argument("Unknown enum variant: " + member.member().name());
    return &context.create<I::EnumConstant>(source(member), *enumeration, it - names.begin());
}

static const I::ValueExpr& matchPattern(Translation& t, A::Expr p, const I::IntegerType* integer) {
    SourceScope scope(t.builder, p);
    if (integer && p.is<A::IntLiteral>())
        return t.builder.integer(*integer, p.as<A::IntLiteral>().value());
    if (integer && p.is<A::UnaryExpr>()) {
        auto unary = p.as<A::UnaryExpr>();
        if (unary.op() == "-" && unary.operand().is<A::IntLiteral>()) {
            auto n = unary.operand().as<A::IntLiteral>().value();
            if (n >= 0) return t.builder.integer(*integer, -n);
        }
    }
    return t.expression(p);
}

template<class Match, class Arms, class Lower>
static const Match& lowerMatch(Translation& t, A::Expr input, const Arms& arms, Lower lower) {
    const auto& subject = t.expression(input);
    auto enumeration = dynamic_cast<const I::EnumType*>(&subject.type);
    auto integer = dynamic_cast<const I::IntegerType*>(&subject.type);
    if (!enumeration && !integer && subject.type.kind != I::TypeKind::Bool)
        throw std::invalid_argument("Expected enum, Bool or integer match subject");
    std::set<std::int64_t> seen;
    bool fallback = false;
    std::remove_const_t<decltype(Match::cases)> cases;
    for (auto arm : arms) {
        A::Expr p = arm.pattern();
        if (fallback) throw std::invalid_argument("Wildcard must be the last match arm");
        if (p.is<A::Identifier>() && identifier(p) == "_") {
            fallback = true;
            cases.push_back(lower(nullptr, arm));
            continue;
        }
        const auto& v = matchPattern(t, p, integer);
        if (&v.type != &subject.type) throw std::invalid_argument("Match pattern type mismatch");
        std::int64_t key;
        if (auto x = dynamic_cast<const I::EnumConstant*>(&v)) key = x->tag;
        else if (auto x = dynamic_cast<const I::BoolConstant*>(&v)) key = x->value;
        else if (auto x = dynamic_cast<const I::IntegerConstant*>(&v)) key = x->value;
        else throw std::invalid_argument("Expected constant match pattern");
        if (!seen.insert(key).second) throw std::invalid_argument("Duplicate match pattern");
        cases.push_back(lower(&v, arm));
    }
    if (!fallback) {
        if (enumeration) {
            for (size_t i = 0; i < enumeration->variants.size(); ++i)
                if (!seen.contains(i))
                    throw std::invalid_argument("Non-exhaustive match, missing " + enumeration->variants[i]);
        } else if (integer || seen.size() != 2) {
            throw std::invalid_argument("Non-exhaustive match, add a wildcard");
        }
    }
    return t.context.create<Match>(t.builder.source(), subject, std::move(cases));
}

IRTranslate::IRTranslate() {
    onExpr(A::MatchExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto match = e.as<A::MatchExpr>();
        return lowerMatch<I::MatchExpr>(t, match.subject(), match.arms(),
            [&](const I::ValueExpr* p, A::MatchArm arm) { return I::MatchArm{p, t.expression(arm.result())}; });
    });
    onStmt(A::MatchStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto match = s.as<A::MatchStmt>();
        return lowerMatch<I::MatchStmt>(t, match.subject(), match.arms(),
            [&](const I::ValueExpr* p, A::MatchStmtArm arm) { return I::Case{p, t.branch(arm.body())}; });
    });
    onExpr(A::BinaryExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.binary(e);
    });
    auto allocate = [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        bool rows = e.is<A::NewRows>();
        const auto& element = t.type(rows ? e.as<A::NewRows>().type() : e.as<A::NewExpr>().type());
        if (element.kind == I::TypeKind::Void) throw std::invalid_argument("Cannot allocate Void");
        I::Values dims;
        auto dimensions = rows ? std::vector<A::Expr>{e.as<A::NewRows>().rows(), e.as<A::NewRows>().columns()}
                               : e.as<A::NewExpr>().dimensions();
        for (auto dim : dimensions) {
            const auto& value = t.expression(dim);
            if (value.type.kind != I::TypeKind::Integer)
                throw std::invalid_argument("Expected integer array length");
            if (dim.is<A::UnaryExpr>() && dim.as<A::UnaryExpr>().op() == "-" &&
                dim.as<A::UnaryExpr>().operand().is<A::IntLiteral>() &&
                dim.as<A::UnaryExpr>().operand().as<A::IntLiteral>().value() > 0)
                throw std::invalid_argument("Negative array length");
            dims.push_back(&value);
        }
        if (rows) {
            const auto& row = t.builder.types.heapArray(element, 1);
            const auto& type = t.builder.types.heapArray(row, 1);
            return t.context.create<I::AllocateExpr>(source(e), type, row, nullptr, std::move(dims));
        }
        auto args = e.as<A::NewExpr>().arguments();
        if (!dims.empty()) {
            if (!args.empty()) throw std::invalid_argument("Unexpected array initializer");
            const auto& type = t.builder.types.heapArray(element, dims.size());
            return t.context.create<I::AllocateExpr>(source(e), type, element, nullptr, std::move(dims));
        }
        const I::ValueExpr* init = nullptr;
        if (auto record = dynamic_cast<const I::StructType*>(&element)) {
            const auto& name = record->symbol.name;
            auto* owner = &t.run;
            for (const auto& [path, dep] : t.run.imports)
                if (dep->module == record->symbol.owner) owner = dep;
            if (owner->module != record->symbol.owner)
                throw std::invalid_argument("No visible constructor: " + name);
            init = &t.apply(owner->callables.at(name), args);
        } else if (!args.empty()) {
            if (args.size() != 1) throw std::invalid_argument("Expected one initializer");
            init = &t.checkedExpression(args.front(), element);
        }
        if (init && &init->type != &element) throw std::invalid_argument("Allocation initializer type mismatch");
        return t.context.create<I::AllocateExpr>(source(e), t.builder.types.pointer(element),
                                                 element, init, I::Values{});
    };
    onExpr(A::NewExpr::kindName(), allocate);
    onExpr(A::NewRows::kindName(), allocate);
    onExpr(A::UnaryExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto unary = e.as<A::UnaryExpr>();
        if (unary.op() == "*") return t.builder.load(t.place(e));
        if (!borrowMode(e).empty())
            throw std::invalid_argument("A borrow requires a local binding or a matching reference parameter");
        const auto& value = t.expression(unary.operand());
        auto op = unary.op();
        auto kind = value.type.kind;
        if (kind == I::TypeKind::Float && op == "-")
            return t.context.create<I::UnaryExpr>(source(e), value.type, I::UnaryOp::Negate, value);
        if ((kind == I::TypeKind::Integer || kind == I::TypeKind::Float) && op == "+") return value;
        if (kind == I::TypeKind::Integer && (op == "-" || op == "~"))
            return t.context.create<I::UnaryExpr>(t.builder.source(), value.type,
                op == "-" ? I::UnaryOp::Negate : I::UnaryOp::Complement, value);
        if (kind == I::TypeKind::Bool && op == "!")
            return t.context.create<I::UnaryExpr>(t.builder.source(), value.type, I::UnaryOp::Not, value);
        throw std::invalid_argument("Unsupported unary operation or operand type: " + op);
    });
    onExpr(A::IntLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.builder.integer(t.builder.types.integer(32), e.as<A::IntLiteral>().value());
    });
    onExpr(A::ListNode::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        I::Values items;
        for (auto item : e.as<A::ListNode>().items())
            items.push_back(&t.expression(A::Expr(item.node())));
        return t.builder.array(std::move(items));
    });
    onExpr(A::IndexExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.builder.load(t.place(e));
    });
    onExpr(A::MemberExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        if (auto value = t.enumValue(e.as<A::MemberExpr>())) return *value;
        return t.builder.load(t.place(e));
    });
    onExpr(A::FloatLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.expected(e, t.builder.types.floating());
    });
    onExpr(A::BoolLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto value = e.as<A::BoolLiteral>().value();
        if (value != 0 && value != 1) throw std::invalid_argument("Invalid Boolean literal");
        return t.context.create<I::BoolConstant>(t.builder.source(), t.builder.types.primitive(I::TypeKind::Bool),
                                                 value != 0);
    });
    onExpr(A::StringLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.context.create<I::StringConstant>(t.builder.source(), t.builder.types.primitive(I::TypeKind::String),
                                                   e.as<A::StringLiteral>().value());
    });
    onExpr(A::Identifier::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.read(e.as<A::Identifier>());
    });
    onExpr(A::MacroCall::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.expand(e.as<A::MacroCall>());
    });
    onExpr(A::SpliceExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto expr = e.as<A::SpliceExpr>().expression();
        if (auto value = t.evaluate(expr)) {
            if (auto fragment = std::get_if<Translation::Template>(&*value)) return (*fragment)();
            throw std::invalid_argument("Expected Syntax in splice");
        }
        auto name = identifier(expr);
        if (auto arg = std::get_if<Translation::Argument>(t.lookup(name)))
            return arg->caller.expression(arg->syntax);
        throw std::invalid_argument("Unknown splice parameter: " + name);
    });
    onExpr(A::CallExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.call(e.as<A::CallExpr>());
    });
    onExpr(A::PostfixExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto post = e.as<A::PostfixExpr>();
        auto op = post.op();
        if (op != "++" && op != "--") throw std::invalid_argument("Unknown postfix operator: " + op);
        return t.context.create<I::PostfixExpr>(source(e), t.place(post.operand()),
            op == "++" ? I::BinaryOp::Add : I::BinaryOp::Subtract);
    });
    onExpr(A::AssignExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto a = e.as<A::AssignExpr>();
        const auto& target = t.place(a.target());
        if (!target.writable && t.run.qualifiers.contains("ownership"))
            throw std::invalid_argument("ownership: cannot write through read-only access");
        if (a.op() == "+=" && a.target().is<A::Identifier>() && t.run.qualifiers.contains("ownership")) {
            const auto& value = t.checkedExpression(a.value(), target.type);
            return t.builder.assign(target, t.builder.binary(I::BinaryOp::Add, t.builder.load(target), value));
        }
        if (a.op() != "=") throw std::invalid_argument("Unsupported assignment: " + a.op());
        return t.builder.assign(target, t.checkedExpression(a.value(), target.type));
    });
    onExpr(A::CastExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto cast = e.as<A::CastExpr>();
        return t.builder.numericCast(t.expression(cast.value()), t.type(cast.type()));
    });
    onExpr(A::BlockExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto x = e.as<A::BlockExpr>();
        Translation scope(t.run, &t);
        const auto& body = scope.block(x.body().statements());
        return t.context.create<I::BlockExpr>(t.builder.source(), body, scope.expression(x.result()));
    });
    onStmt(A::Block::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        Translation child(t.run, &t);
        SourceScope scope(child.builder, s);
        return child.block(s.as<A::Block>().statements());
    });
    onStmt(A::ExprStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        return t.context.create<I::ExprStmt>(t.builder.source(), t.expression(s.as<A::ExprStmt>().expression()));
    });
    auto declareLocal = [](Translation& t, A::Stmt s) -> const I::Stmt& {
        bool reference = false;
        bool direct = s.is<A::DirectInit>();
        auto name = direct ? s.as<A::DirectInit>().name().name() : s.as<A::VarDecl>().name().name();
        if (t.symbols.contains(name))
            throw std::invalid_argument("Duplicate variable: " + name);
        bool writable = true;
        auto localType = [&](A::TypeExpr syntax) -> const I::Type* {
            writable = !syntax.is<A::ConstType>();
            if (!writable) syntax = syntax.as<A::ConstType>().base();
            return &t.type(syntax);
        };
        const I::Type* declared = nullptr;
        const I::ValueExpr* value = nullptr;
        if (direct) {
            auto d = s.as<A::DirectInit>();
            auto args = d.arguments();
            if (args.size() != 1)
                throw std::invalid_argument("Direct initialization expects one argument: " + name);
            declared = localType(d.type());
            value = &t.checkedExpression(args.front(), *declared);
            if (&value->type != declared) value = &t.builder.numericCast(*value, *declared);
        } else {
            auto d = s.as<A::VarDecl>();
            if (d.type()) declared = localType(d.type().value());
            if (!writable && !d.initializer()) throw std::invalid_argument("Uninitialized const: " + name);
            if (d.initializer()) {
                auto init = d.initializer().value();
                auto mode = borrowMode(init);
                reference = !mode.empty();
                if (d.type() && (reference || d.type().value().is<A::RefType>())) {
                    if (!d.type().value().is<A::RefType>() || d.type().value().as<A::RefType>().mode() != mode)
                        throw std::invalid_argument("Reference initializer mode mismatch");
                }
                value = reference ? &t.borrow(init) :
                        declared ? &t.checkedExpression(init, *declared) : &t.expression(init);
            }
            if (!value && d.type() && d.type().value().is<A::RefType>())
                throw std::invalid_argument("Reference requires an initializer");
            if (!declared && !value) throw std::invalid_argument("Cannot infer type: " + name);
        }
        const auto& type = declared ? *declared : value->type;
        if (type.kind == I::TypeKind::Void) throw std::invalid_argument("Void variable: " + name);
        if (!value && type.kind == I::TypeKind::HeapArray)
            throw std::invalid_argument("Uninitialized heap array: " + name);
        const auto& v = t.context.create<I::LocalSymbol>(t.builder.source(), name, type, writable, t.localOwner);
        const auto& decl = t.context.create<I::VariableDeclStmt>(t.builder.source(), v, value);
        if (reference) t.run.ownership.references.insert(&v);
        t.symbols.emplace(name, &v);
        return decl;
    };
    onStmt(A::VarDecl::kindName(), declareLocal);
    onStmt(A::DirectInit::kindName(), declareLocal);
    auto move = [](Translation& t, A::Stmt s) -> const I::Stmt& {
        bool fresh = s.is<A::MoveDecl>();
        auto rhs = fresh ? s.as<A::MoveDecl>().value() : s.as<A::MoveStmt>().value();
        if (!rhs.is<A::Identifier>())
            throw std::invalid_argument("Move requires a source binding");
        const auto& value = t.builder.load(t.place(rhs));
        t.run.ownership.moves.insert(&value);
        if (!fresh) {
            const auto& target = t.place(s.as<A::MoveStmt>().target());
            return t.context.create<I::ExprStmt>(source(s), t.builder.assign(target, value));
        }
        auto decl = s.as<A::MoveDecl>();
        auto name = decl.name().name();
        if (decl.type() && decl.type().value().is<A::RefType>())
            throw std::invalid_argument("Cannot initialize a reference by moving");
        const auto& type = decl.type() ? t.type(decl.type().value()) : value.type;
        const auto& local = t.context.create<I::LocalSymbol>(source(s), name, type, true, t.localOwner);
        if (!t.symbols.emplace(name, &local).second)
            throw std::invalid_argument("Duplicate variable: " + name);
        return t.context.create<I::VariableDeclStmt>(source(s), local, &value);
    };
    onStmt(A::MoveDecl::kindName(), move);
    onStmt(A::MoveStmt::kindName(), move);
    auto release = [](Translation& t, A::Stmt s) -> const I::Stmt& {
        bool array = s.is<A::DeleteArrayStmt>();
        const auto& target = t.expression(array ? s.as<A::DeleteArrayStmt>().target()
                                                : s.as<A::DeleteStmt>().target());
        if (target.type.kind != (array ? I::TypeKind::HeapArray : I::TypeKind::Pointer))
            throw std::invalid_argument(array ? "delete[] requires a heap array" : "delete requires a pointer");
        return t.context.create<I::FreeStmt>(source(s), target);
    };
    onStmt(A::DeleteStmt::kindName(), release);
    onStmt(A::DeleteArrayStmt::kindName(), release);
    onStmt(A::DeferStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto action = s.as<A::DeferStmt>().action();
        if (!action.is<A::ExprStmt>() && !action.is<A::DeleteStmt>() && !action.is<A::DeleteArrayStmt>())
            throw std::invalid_argument("defer requires an expression statement");
        Translation cleanup(t.run, &t);
        cleanup.function = nullptr;
        cleanup.loop = nullptr;
        const auto& stmt = cleanup.statement(action);
        if (auto expr = dynamic_cast<const I::ExprStmt*>(&stmt); expr && expr->expression.type.kind != I::TypeKind::Void)
            throw std::invalid_argument("defer requires a Void action");
        if (!t.region)
            t.region = &t.context.create<I::LabelSymbol>(source(s), "cleanup", t.localOwner);
        return t.context.create<I::CleanupStmt>(source(s), *t.region, stmt);
    });
    onStmt(A::ReturnStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        if (!t.function) throw std::invalid_argument("Return outside function");
        auto result = s.as<A::ReturnStmt>().value();
        auto* value = result ? &t.checkedExpression(result.value(), t.function->signature.result) : nullptr;
        return t.context.create<I::ReturnStmt>(t.builder.source(), *t.function, value, t.cleanups(false));
    });
    onStmt(A::IfStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto branch = s.as<A::IfStmt>();
        const auto& condition = t.expression(branch.condition());
        const auto& yes = t.branch(branch.thenBranch());
        auto other = branch.elseBranch();
        const auto* no = other ? &t.branch(other.value()) : nullptr;
        return t.context.create<I::IfStmt>(t.builder.source(), condition, yes, no);
    });
    using Test = I::WhileStmt::Test;
    auto registerLoop = [this]<typename Node>(Test mode) {
        onStmt(Node::kindName(), [mode](Translation& t, A::Stmt s) -> const I::Stmt& {
            auto loop = s.as<Node>();
            Translation scope(t.run, &t);
            scope.loop = &t.context.create<I::LabelSymbol>(t.builder.source(), "while", t.localOwner);
            const auto& cond = t.expression(loop.condition());
            return t.context.create<I::WhileStmt>(t.builder.source(), *scope.loop, cond,
                                                  scope.branch(loop.body()), mode);
        });
    };
    registerLoop.operator()<A::WhileStmt>(Test::While);
    registerLoop.operator()<A::DoWhileStmt>(Test::DoWhile);
    registerLoop.operator()<A::DoUntilStmt>(Test::DoUntil);
    onStmt(A::ForStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto loop = s.as<A::ForStmt>();
        Translation scope(t.run, &t);
        auto initSyntax = loop.init();
        if (!initSyntax.is<A::VarDecl>() && !initSyntax.is<A::DirectInit>() && !initSyntax.is<A::ExprStmt>())
            throw std::invalid_argument("Expected variable or expression in for initializer");
        const auto& init = scope.statement(initSyntax);
        const auto& cond = scope.expression(loop.condition());
        const auto& step = scope.expression(loop.step());
        scope.loop = &t.context.create<I::LabelSymbol>(t.builder.source(), "for", t.localOwner);
        const auto& body = scope.branch(loop.body());
        return t.context.create<I::ForStmt>(t.builder.source(), *scope.loop, init, cond, step, body);
    });
    onStmt(A::BreakStmt::kindName(), [](Translation& t, A::Stmt) -> const I::Stmt& {
        if (!t.loop) throw std::invalid_argument("Break outside loop");
        return t.context.create<I::BreakStmt>(t.builder.source(), *t.loop, t.cleanups(true));
    });
    onStmt(A::ContinueStmt::kindName(), [](Translation& t, A::Stmt) -> const I::Stmt& {
        if (!t.loop) throw std::invalid_argument("Continue outside loop");
        return t.context.create<I::ContinueStmt>(t.builder.source(), *t.loop, t.cleanups(true));
    });
}

}
}
