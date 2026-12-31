#include "IRTranslate.h"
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
    };
    const I::FunctionSymbol* function = nullptr;
    const I::StructType* record = nullptr;
    std::vector<Parameter> parameters;
};

struct Translation::Run {
    const IRTranslate& pass;
    I::IRContext& context;
    const I::ModuleSymbol* module;
    std::map<std::string, Callable> callables;
    std::map<std::string, const Callable*> exports;
    std::map<std::string, const I::StructType*> records;
    std::map<std::string, A::MacroDecl> macros;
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

const I::Type& Translation::type(A::TypeExpr syntax) {
    if (syntax.is<A::PointerType>()) {
        auto base = syntax.as<A::PointerType>().base();
        bool writable = !base.is<A::ConstType>();
        if (!writable) base = base.as<A::ConstType>().base();
        return builder.types.pointer(type(base), writable);
    }
    if (syntax.is<A::ArrayType>()) {
        auto array = syntax.as<A::ArrayType>();
        auto size = array.size();
        if (!size || !size.value().is<A::IntLiteral>() || size.value().as<A::IntLiteral>().value() < 0)
            throw std::invalid_argument("Expected a non-negative fixed array length");
        return builder.types.array(type(array.element()), size.value().as<A::IntLiteral>().value());
    }
    if (syntax.is<A::FunctionType>()) {
        auto fn = syntax.as<A::FunctionType>();
        I::Types args;
        for (auto p : fn.parameters()) args.push_back(&type(p));
        return builder.types.function(std::move(args), type(fn.result()));
    }
    auto name = syntax.as<A::NamedType>().name();
    if (name == "Byte") return builder.types.integer(8, false);
    if (name == "Int" || name == "Int32" || name == "int") return builder.types.integer(32);
    if (name == "Int64") return builder.types.integer(64);
    if (name == "Float" || name == "Float64") return builder.types.floating();
    if (name == "Bool") return builder.types.primitive(I::TypeKind::Bool);
    if (name == "String") return builder.types.primitive(I::TypeKind::String);
    if (name == "Void" || name == "void") return builder.types.primitive(I::TypeKind::Void);
    if (auto it = run.records.find(name); it != run.records.end()) return *it->second;
    return located(syntax, [&]() -> const I::Type& {
        auto separator = name.rfind('.');
        if (separator == std::string::npos)
            return *run.imported(name, &Run::records, "type").records.at(name);
        auto path = name.substr(0, separator);
        auto local = name.substr(separator + 1);
        return *run.imported(local, &Run::records, "type", path).records.at(local);
    });
}

void Translation::declareStruct(A::StructDecl decl) {
    auto name = decl.name().name();
    static const std::set<std::string> reserved{
        "Byte", "Int", "Int32", "int", "Int64", "Float", "Float64", "Bool", "String", "Void", "void"
    };
    if (reserved.count(name) || run.records.count(name))
        throw std::invalid_argument("Duplicate type: " + name);
    const auto& symbol = context.create<I::TypeSymbol>(source(decl), name, run.module);
    const auto& type = builder.types.record(symbol);
    run.records.emplace(name, &type);
    auto& ctor = run.callables[name];
    ctor.record = &type;
    run.exports.emplace(name, &ctor);
}

const I::ValueExpr* Translation::defaultValue(A::OptionalChild<A::Expr> syntax,
                                              const I::Type& type, const std::string& name) {
    if (!syntax) return nullptr;
    auto value = syntax.value();
    return located(value, [&]() -> const I::ValueExpr* {
        if (!value.is<A::IntLiteral>() && !value.is<A::FloatLiteral>() &&
            !value.is<A::BoolLiteral>() && !value.is<A::StringLiteral>() &&
            !value.is<A::NullLiteral>())
            throw std::invalid_argument("Expected literal default: " + name);
        const auto& result = expected(value, type);
        if (&result.type != &type) throw std::invalid_argument("Default type mismatch: " + name);
        return &result;
    });
}

void Translation::prescan(A::Decl decl) {
    if (decl.is<A::StructDecl>()) {
        auto record = decl.as<A::StructDecl>();
        const auto& symbol = run.records.at(record.name().name())->symbol;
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
    if (!inserted) throw std::invalid_argument("Duplicate function or constructor: " + name);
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
        metadata.push_back({name, &t, defaultValue(p.defaultValue(), t, name)});
    }
    const bool visible = modifiers.empty() || modifiers.front().name() == "public";
    const auto& result = type(fn.result());
    auto aggregate = [](const I::Type* t) {
        return t->kind == I::TypeKind::Struct || t->kind == I::TypeKind::Array;
    };
    // Aggregate values retain the native Elite ABI. C callers use pointers.
    const bool scalar = !aggregate(&result) && !std::any_of(params.begin(), params.end(), aggregate);
    const auto cc = !fn.body() || (visible && scalar) ? I::Convention::C : I::Convention::Elite;
    const auto& sig = builder.types.function(std::move(params), result, cc);
    const auto& sym = context.create<I::FunctionSymbol>(source(fn), name, sig, run.module);
    entry->second.function = &sym;
    if (visible)
        run.exports.emplace(name, &entry->second);
}

const I::FunctionDecl& Translation::define(A::FunctionDecl fn) {
    Translation body(run);
    body.function = run.callables.at(fn.name().name()).function;
    body.localOwner = body.function;
    I::Parameters params;
    for (auto p : fn.parameters()) {
        auto name = p.name().name();
        const auto& type = *body.function->signature.parameters.at(params.size());
        const auto& sym = context.create<I::ParameterSymbol>(source(p), name, type, false,
                                                             body.function);
        if (!body.variables.emplace(name, &sym).second)
            throw std::invalid_argument("Duplicate parameter: " + name);
        params.push_back(&sym);
    }
    const I::BlockStmt* code = nullptr;
    if (fn.body()) {
        auto block = fn.body().value();
        SourceScope scope(body.builder, block);
        code = &body.block(block.statements());
    }
    return context.create<I::FunctionDecl>(source(fn), *body.function, std::move(params), code,
                                           run.exports.contains(body.function->name));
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
        if (d.is<A::StructDecl>()) located(d, [&] { t.declareStruct(d.as<A::StructDecl>()); });
    for (auto d : declarations)
        if (!d.is<A::ImportDecl>()) located(d, [&] { t.prescan(d); });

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
        if (d.is<A::StructDecl>()) {
            const auto& record = run.records.at(d.as<A::StructDecl>().name().name())->symbol;
            located(d, [&] { visit(visit, &record); });
            members.push_back(&builder.types.definition(builder.types.record(record)));
        } else if (d.is<A::FunctionDecl>()) {
            located(d, [&] { members.push_back(&t.define(d.as<A::FunctionDecl>())); });
        }
    }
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
    return dispatch(*this, run.pass.expressions, e);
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
        const auto& lowered = statement(item);
        stmts.push_back(&lowered);
        // Snapshot only after registration. Earlier exits must not run this action.
        if (auto cleanup = dynamic_cast<const I::CleanupStmt*>(&lowered))
            registered.push_back(cleanup);
    }
    I::Cleanups normal(registered.rbegin(), registered.rend());
    return context.create<I::BlockStmt>(builder.source(), std::move(stmts), std::move(normal));
}

const Translation::Callable& Translation::lookupCallee(A::Expr callee) {
    if (callee.is<A::MemberExpr>()) {
        auto member = callee.as<A::MemberExpr>();
        auto path = member.object();
        std::string suffix;
        while (path.is<A::MemberExpr>()) {
            auto part = path.as<A::MemberExpr>();
            suffix = "." + part.member().name() + suffix;
            path = part.object();
        }
        auto package = identifier(path) + suffix;
        auto name = member.member().name();
        return *run.imported(name, &Run::exports, "function", package).exports.at(name);
    }
    auto name = identifier(callee);
    for (auto scope = this; scope; scope = scope->parent) {
        if (scope->variables.count(name)) throw std::invalid_argument("Not callable: " + name);
        auto arg = scope->arguments.find(name);
        if (arg != scope->arguments.end())
            return arg->second.caller.lookupCallee(arg->second.syntax);
    }
    if (auto local = run.callables.find(name); local != run.callables.end()) return local->second;
    return *run.imported(name, &Run::exports, "function").exports.at(name);
}

const I::ValueExpr& Translation::call(A::CallExpr syntax) {
    const auto& target = lookupCallee(syntax.callee());
    const auto& params = target.parameters;
    const auto& name = target.record ? target.record->symbol.name : target.function->name;
    auto invoke = [&](I::Values args) -> const I::ValueExpr& {
        if (target.record) return builder.construct(*target.record, std::move(args));
        return builder.call(*target.function, std::move(args));
    };
    I::Values values(params.size());
    std::vector<std::size_t> order;
    bool named = false;
    for (auto arg : syntax.arguments()) {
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
        values[index] = &expected(arg, *params[index].type);
        order.push_back(index);
    }
    for (std::size_t i = 0; i < params.size(); ++i) {
        if (!values[i]) values[i] = params[i].fallback;
        if (!values[i]) throw std::invalid_argument("Missing argument: " + params[i].name);
        if (&values[i]->type != params[i].type)
            throw std::invalid_argument("Argument type mismatch: " + params[i].name);
    }
    if (std::is_sorted(order.begin(), order.end())) return invoke(std::move(values));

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
    return *result;
}

const I::ValueExpr& Translation::expected(A::Expr e, const I::Type& target) {
    auto integer = dynamic_cast<const I::IntegerType*>(&target);
    if (e.is<A::IntLiteral>() && integer && !integer->isSigned && integer->bits == 8) {
        SourceScope scope(builder, e);
        return builder.integer(*integer, e.as<A::IntLiteral>().value());
    }
    if (e.is<A::NullLiteral>() && target.kind == I::TypeKind::Pointer)
        return context.create<I::NullConstant>(source(e), target);
    if (e.is<A::ListNode>()) {
        if (auto array = dynamic_cast<const I::ArrayType*>(&target)) {
            auto items = e.as<A::ListNode>().items();
            if (items.size() != array->length)
                throw std::invalid_argument("Array length mismatch");
            I::Values elements;
            for (auto item : items) {
                const auto& element = expected(A::Expr(item.node()), array->element);
                if (&element.type != &array->element)
                    throw std::invalid_argument("Array element type mismatch");
                elements.push_back(&element);
            }
            return context.create<I::ArrayExpr>(source(e), target, std::move(elements));
        }
    }
    return expression(e);
}

const I::PlaceExpr& Translation::projectionBase(A::Expr e) {
    if (e.is<A::Identifier>() || e.is<A::MemberExpr>() || e.is<A::IndexExpr>())
        return place(e);
    return context.create<I::MaterializeExpr>(source(e), expression(e));
}

const I::PlaceExpr& Translation::place(A::Expr e) {
    SourceScope scopeOrigin(builder, e);
    if (e.is<A::MemberExpr>()) {
        auto member = e.as<A::MemberExpr>();
        const auto& base = projectionBase(member.object());
        return located(member.member(), [&]() -> const I::PlaceExpr& {
            return builder.field(base, member.member().name());
        });
    }
    if (e.is<A::IndexExpr>()) {
        auto subscript = e.as<A::IndexExpr>();
        const auto* base = &projectionBase(subscript.object());
        for (auto index : subscript.indices()) {
            const auto& value = expression(index);
            base = &builder.index(*base, value);
        }
        return *base;
    }
    auto name = identifier(e);
    for (auto scope = this; scope; scope = scope->parent) {
        auto it = scope->variables.find(name);
        if (it != scope->variables.end()) {
            if (auto p = dynamic_cast<const I::ParameterSymbol*>(it->second))
                return context.create<I::ParameterRefExpr>(source(e), *p);
            return builder.local(dynamic_cast<const I::LocalSymbol&>(*it->second));
        }
        auto arg = scope->arguments.find(name);
        if (arg != scope->arguments.end())
            return arg->second.caller.place(arg->second.syntax);
    }
    throw std::invalid_argument("Unbound variable: " + name);
}

const I::ValueExpr& Translation::read(A::Identifier id) {
    for (auto scope = this; scope; scope = scope->parent) {
        if (scope->variables.count(id.name())) break;
        auto arg = scope->arguments.find(id.name());
        if (arg != scope->arguments.end())
            return arg->second.caller.expression(arg->second.syntax);
    }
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
        frame.arguments.emplace(params[i].name(), Argument{*this, args[i]});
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

static const I::ValueExpr& binary(Translation& t, A::Expr e) {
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
    const auto& left = t.expression(x.left());
    const auto& right = t.expression(x.right());
    auto op = x.op();
    auto arith = arithmetic.find(op);
    if (arith != arithmetic.end()) return t.builder.binary(arith->second, left, right);
    const auto& boolean = t.builder.types.primitive(I::TypeKind::Bool);
    if (&left.type == &boolean && &right.type == &boolean && (op == "&&" || op == "||"))
        return t.context.create<I::LogicalExpr>(t.builder.source(), boolean,
            op == "&&" ? I::LogicalOp::And : I::LogicalOp::Or, left, right);
    auto cmp = comparisons.find(op);
    if (cmp != comparisons.end() && &left.type == &right.type &&
        (left.type.kind == I::TypeKind::Integer || left.type.kind == I::TypeKind::Float ||
         (&left.type == &boolean && (op == "==" || op == "!="))))
        return t.context.create<I::CompareExpr>(t.builder.source(), boolean, cmp->second, left, right);
    throw std::invalid_argument("Unsupported binary operation or operand types: " + op);
}

IRTranslate::IRTranslate() {
    onExpr(A::BinaryExpr::kindName(), binary);
    onExpr(A::UnaryExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto unary = e.as<A::UnaryExpr>();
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
        return t.builder.load(t.place(e));
    });
    onExpr(A::FloatLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto text = e.as<A::FloatLiteral>().spelling();
        double value;
        const auto end = text.data() + text.size();
        auto parsed = std::from_chars(text.data(), end, value);
        if (parsed.ec != std::errc() || parsed.ptr != end || !std::isfinite(value))
            throw std::invalid_argument("Invalid Float literal: " + text);
        return t.context.create<I::FloatConstant>(source(e), t.builder.types.floating(), value);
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
        auto name = identifier(e.as<A::SpliceExpr>().expression());
        for (auto scope = &t; scope; scope = scope->parent) {
            auto arg = scope->arguments.find(name);
            if (arg != scope->arguments.end())
                return arg->second.caller.expression(arg->second.syntax);
        }
        throw std::invalid_argument("Unknown splice parameter: " + name);
    });
    onExpr(A::CallExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.call(e.as<A::CallExpr>());
    });
    onExpr(A::AssignExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto a = e.as<A::AssignExpr>();
        if (a.op() != "=") throw std::invalid_argument("Unsupported assignment: " + a.op());
        const auto& target = t.place(a.target());
        return t.builder.assign(target, t.expected(a.value(), target.type));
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
    onStmt(A::VarDecl::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto d = s.as<A::VarDecl>();
        auto name = d.name().name();
        if (t.variables.count(name)) throw std::invalid_argument("Duplicate variable: " + name);
        auto init = d.initializer();
        auto annotation = d.type();
        if (!init && !annotation) throw std::invalid_argument("Cannot infer type: " + name);
        bool writable = !annotation || !annotation.value().is<A::ConstType>();
        const I::Type* declared = nullptr;
        if (annotation) {
            auto syntax = annotation.value();
            if (!writable) syntax = syntax.as<A::ConstType>().base();
            declared = &t.type(syntax);
        }
        if (!writable && !init) throw std::invalid_argument("Uninitialized const: " + name);
        const I::ValueExpr* value = nullptr;
        if (init) value = declared ? &t.expected(init.value(), *declared) : &t.expression(init.value());
        const auto& type = declared ? *declared : value->type;
        if (type.kind == I::TypeKind::Void) throw std::invalid_argument("Void variable: " + name);
        const auto& v = t.context.create<I::LocalSymbol>(t.builder.source(), name, type, writable, t.localOwner);
        const auto& decl = t.context.create<I::VariableDeclStmt>(t.builder.source(), v, value);
        t.variables.emplace(name, &v);
        return decl;
    });
    onStmt(A::DeferStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto action = s.as<A::DeferStmt>().action();
        if (!action.is<A::ExprStmt>())
            throw std::invalid_argument("defer requires an expression statement");
        Translation cleanup(t.run, &t);
        cleanup.function = nullptr;
        cleanup.loop = nullptr;
        const auto& expr = cleanup.expression(action.as<A::ExprStmt>().expression());
        if (expr.type.kind != I::TypeKind::Void)
            throw std::invalid_argument("defer requires a Void action");
        const auto& stmt = t.context.create<I::ExprStmt>(source(action), expr);
        if (!t.region)
            t.region = &t.context.create<I::LabelSymbol>(source(s), "cleanup", t.localOwner);
        return t.context.create<I::CleanupStmt>(source(s), *t.region, stmt);
    });
    onStmt(A::ReturnStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        if (!t.function) throw std::invalid_argument("Return outside function");
        auto result = s.as<A::ReturnStmt>().value();
        return t.context.create<I::ReturnStmt>(t.builder.source(), *t.function,
                                               result ? &t.expected(result.value(), t.function->signature.result) : nullptr, t.cleanups(false));
    });
    onStmt(A::IfStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto branch = s.as<A::IfStmt>();
        const auto& condition = t.expression(branch.condition());
        const auto& yes = t.branch(branch.thenBranch());
        auto other = branch.elseBranch();
        const auto* no = other ? &t.branch(other.value()) : nullptr;
        return t.context.create<I::IfStmt>(t.builder.source(), condition, yes, no);
    });
    onStmt(A::WhileStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto loop = s.as<A::WhileStmt>();
        Translation scope(t.run, &t);
        scope.loop = &t.context.create<I::LabelSymbol>(t.builder.source(), "while", t.localOwner);
        const auto& cond = t.expression(loop.condition());
        return t.context.create<I::WhileStmt>(t.builder.source(), *scope.loop, cond, scope.branch(loop.body()));
    });
    onStmt(A::ForStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto loop = s.as<A::ForStmt>();
        Translation scope(t.run, &t);
        auto initSyntax = loop.init();
        if (!initSyntax.is<A::VarDecl>() && !initSyntax.is<A::ExprStmt>())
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
