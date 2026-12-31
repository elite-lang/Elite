#include "IRTranslate.h"
#include <set>

namespace Elite {
namespace Translater {

namespace A = AST;
namespace I = IR;

struct Translation::Run {
    const IRTranslate& pass;
    I::IRContext& context;
    const I::ModuleSymbol* module;
    std::map<std::string, const I::FunctionSymbol*> functions;
    std::map<std::string, A::MacroDecl> macros;
    unsigned depth = 0;
    unsigned remaining = 10000;

    Run(const IRTranslate& p, I::IRContext& c, const I::ModuleSymbol* m = nullptr)
        : pass(p), context(c), module(m) {}
};

Translation::Translation(Run& r, Translation* outer)
    : context(r.context), builder(context), run(r), parent(outer),
      function(outer ? outer->function : nullptr), localOwner(outer ? outer->localOwner : nullptr),
      loop(outer ? outer->loop : nullptr) {}

static std::string identifier(A::Expr e) {
    if (!e.is<A::Identifier>()) throw std::invalid_argument("Expected identifier, got " + e.kind());
    return e.as<A::Identifier>().name();
}

const I::Type& Translation::type(A::TypeExpr syntax) {
    auto name = syntax.as<A::NamedType>().name();
    if (name == "Int" || name == "Int32" || name == "int") return builder.types.integer(32);
    if (name == "Int64") return builder.types.integer(64);
    if (name == "Bool") return builder.types.primitive(I::TypeKind::Bool);
    if (name == "String") return builder.types.primitive(I::TypeKind::String);
    if (name == "Void" || name == "void") return builder.types.primitive(I::TypeKind::Void);
    throw std::invalid_argument("Unknown type: " + name);
}

void Translation::prescan(A::Decl decl) {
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
    if (!fn.modifiers().empty()) throw std::invalid_argument("Unsupported modifiers: " + name);
    I::Types params;
    for (auto p : fn.parameters()) {
        if (p.defaultValue()) throw std::invalid_argument("Unsupported default argument: " + name);
        params.push_back(&type(p.type()));
    }
    const auto& sig = builder.types.function(std::move(params), type(fn.result()));
    const auto& sym = context.create<I::FunctionSymbol>({}, name, sig, run.module);
    if (!run.functions.emplace(name, &sym).second)
        throw std::invalid_argument("Duplicate function: " + name);
}

const I::FunctionDecl& Translation::define(A::FunctionDecl fn) {
    Translation body(run);
    body.function = run.functions.at(fn.name().name());
    body.localOwner = body.function;
    I::Parameters params;
    for (auto p : fn.parameters()) {
        auto name = p.name().name();
        const auto& sym = context.create<I::ParameterSymbol>({}, name, type(p.type()), false,
                                                             body.function);
        if (!body.variables.emplace(name, &sym).second)
            throw std::invalid_argument("Duplicate parameter: " + name);
        params.push_back(&sym);
    }
    const auto* code = fn.body() ? &body.block(fn.body().value().statements()) : nullptr;
    return context.create<I::FunctionDecl>({}, *body.function, std::move(params), code);
}

const I::Module& IRTranslate::translate(I::IRContext& ctx, A::Module module, std::string name) const {
    const auto& symbol = ctx.create<I::ModuleSymbol>({}, std::move(name));
    Translation::Run run(*this, ctx, &symbol);
    Translation t(run);
    auto declarations = module.declarations();
    for (auto d : declarations) t.prescan(d);
    I::Declarations members;
    for (auto d : declarations)
        if (d.is<A::FunctionDecl>()) members.push_back(&t.define(d.as<A::FunctionDecl>()));
    return ctx.create<I::Module>({}, symbol, std::move(members));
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
    I::Statements code;
    for (auto s : items)
        if (!s.is<A::MacroDecl>()) code.push_back(&t.statement(s));
    code.push_back(&ctx.create<I::ReturnStmt>({}, main, &t.builder.integer(integer, 0)));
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

const I::ValueExpr& Translation::expression(A::Expr e) {
    auto it = run.pass.expressions.find(e.kind());
    if (it == run.pass.expressions.end())
        throw std::invalid_argument("Missing expression rule: " + e.kind());
    const auto& result = it->second(*this, e);
    context.check(result);
    return result;
}

const I::Stmt& Translation::statement(A::Stmt s) {
    auto it = run.pass.statements.find(s.kind());
    if (it == run.pass.statements.end())
        throw std::invalid_argument("Missing statement rule: " + s.kind());
    const auto& result = it->second(*this, s);
    context.check(result);
    return result;
}

const I::BlockStmt& Translation::block(const std::vector<A::Stmt>& items) {
    I::Statements stmts;
    for (auto item : items) stmts.push_back(&statement(item));
    return context.create<I::BlockStmt>({}, std::move(stmts));
}

const I::FunctionSymbol& Translation::lookupFunction(A::Expr callee) {
    auto name = identifier(callee);
    for (auto scope = this; scope; scope = scope->parent) {
        if (scope->variables.count(name)) throw std::invalid_argument("Not callable: " + name);
        auto arg = scope->arguments.find(name);
        if (arg != scope->arguments.end())
            return arg->second.caller.lookupFunction(arg->second.syntax);
    }
    auto it = run.functions.find(name);
    if (it == run.functions.end()) throw std::invalid_argument("Unknown function: " + name);
    return *it->second;
}

const I::PlaceExpr& Translation::place(A::Expr e) {
    auto name = identifier(e);
    for (auto scope = this; scope; scope = scope->parent) {
        auto it = scope->variables.find(name);
        if (it != scope->variables.end()) {
            if (auto p = dynamic_cast<const I::ParameterSymbol*>(it->second))
                return context.create<I::ParameterRefExpr>({}, *p);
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
    auto it = run.macros.find(name);
    if (it == run.macros.end()) throw std::invalid_argument("Unknown macro: " + name);
    auto params = it->second.parameters();
    auto args = call.arguments();
    if (call.body() || params.size() != args.size())
        throw std::invalid_argument("Macro argument mismatch: " + name);

    Translation frame(run);
    // Generated locals belong to the enclosing function without capturing its scope.
    frame.localOwner = localOwner;
    for (std::size_t i = 0; i < params.size(); ++i)
        frame.arguments.emplace(params[i].name(), Argument{*this, args[i]});
    auto items = it->second.body().statements();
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
    return context.create<I::BlockExpr>({}, body, frame.expression(result));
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
        return t.context.create<I::LogicalExpr>({}, boolean,
            op == "&&" ? I::LogicalOp::And : I::LogicalOp::Or, left, right);
    auto cmp = comparisons.find(op);
    if (cmp != comparisons.end() && &left.type == &right.type &&
        (left.type.kind == I::TypeKind::Integer ||
         (&left.type == &boolean && (op == "==" || op == "!="))))
        return t.context.create<I::CompareExpr>({}, boolean, cmp->second, left, right);
    throw std::invalid_argument("Unsupported binary operation or operand types: " + op);
}

IRTranslate::IRTranslate() {
    onExpr(A::BinaryExpr::kindName(), binary);
    onExpr(A::UnaryExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto unary = e.as<A::UnaryExpr>();
        const auto& value = t.expression(unary.operand());
        auto op = unary.op();
        auto kind = value.type.kind;
        if (kind == I::TypeKind::Integer && op == "+") return value;
        if (kind == I::TypeKind::Integer && (op == "-" || op == "~"))
            return t.context.create<I::UnaryExpr>({}, value.type,
                op == "-" ? I::UnaryOp::Negate : I::UnaryOp::Complement, value);
        if (kind == I::TypeKind::Bool && op == "!")
            return t.context.create<I::UnaryExpr>({}, value.type, I::UnaryOp::Not, value);
        throw std::invalid_argument("Unsupported unary operation or operand type: " + op);
    });
    onExpr(A::IntLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.builder.integer(t.builder.types.integer(32), e.as<A::IntLiteral>().value());
    });
    onExpr(A::BoolLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto value = e.as<A::BoolLiteral>().value();
        if (value != 0 && value != 1) throw std::invalid_argument("Invalid Boolean literal");
        return t.context.create<I::BoolConstant>({}, t.builder.types.primitive(I::TypeKind::Bool),
                                                 value != 0);
    });
    onExpr(A::StringLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.context.create<I::StringConstant>({}, t.builder.types.primitive(I::TypeKind::String),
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
        auto call = e.as<A::CallExpr>();
        const auto& f = t.lookupFunction(call.callee());
        I::Values args;
        for (auto arg : call.arguments()) args.push_back(&t.expression(arg));
        return t.builder.call(f, std::move(args));
    });
    onExpr(A::AssignExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto a = e.as<A::AssignExpr>();
        if (a.op() != "=") throw std::invalid_argument("Unsupported assignment: " + a.op());
        const auto& target = t.place(a.target());
        return t.builder.assign(target, t.expression(a.value()));
    });
    onExpr(A::CastExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto cast = e.as<A::CastExpr>();
        return t.builder.numericCast(t.expression(cast.value()), t.type(cast.type()));
    });
    onExpr(A::BlockExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto x = e.as<A::BlockExpr>();
        Translation scope(t.run, &t);
        const auto& body = scope.block(x.body().statements());
        return t.context.create<I::BlockExpr>({}, body, scope.expression(x.result()));
    });
    onStmt(A::Block::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        return Translation(t.run, &t).block(s.as<A::Block>().statements());
    });
    onStmt(A::ExprStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        return t.context.create<I::ExprStmt>({}, t.expression(s.as<A::ExprStmt>().expression()));
    });
    onStmt(A::VarDecl::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto d = s.as<A::VarDecl>();
        auto name = d.name().name();
        if (t.variables.count(name)) throw std::invalid_argument("Duplicate variable: " + name);
        auto init = d.initializer();
        auto annotation = d.type();
        if (!init && !annotation) throw std::invalid_argument("Cannot infer type: " + name);
        const auto* value = init ? &t.expression(init.value()) : nullptr;
        const auto& type = annotation ? t.type(annotation.value()) : value->type;
        if (type.kind == I::TypeKind::Void) throw std::invalid_argument("Void variable: " + name);
        const auto& v = t.context.create<I::LocalSymbol>({}, name, type, true, t.localOwner);
        const auto& decl = t.context.create<I::VariableDeclStmt>({}, v, value);
        t.variables.emplace(name, &v);
        return decl;
    });
    onStmt(A::ReturnStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        if (!t.function) throw std::invalid_argument("Return outside function");
        auto result = s.as<A::ReturnStmt>().value();
        return t.context.create<I::ReturnStmt>({}, *t.function,
                                               result ? &t.expression(result.value()) : nullptr);
    });
    onStmt(A::IfStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto branch = s.as<A::IfStmt>();
        const auto& condition = t.expression(branch.condition());
        const auto& yes = Translation(t.run, &t).statement(branch.thenBranch());
        auto other = branch.elseBranch();
        const auto* no = other ? &Translation(t.run, &t).statement(other.value()) : nullptr;
        return t.context.create<I::IfStmt>({}, condition, yes, no);
    });
    onStmt(A::WhileStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto loop = s.as<A::WhileStmt>();
        Translation scope(t.run, &t);
        scope.loop = &t.context.create<I::LabelSymbol>({}, "while", t.localOwner);
        const auto& cond = t.expression(loop.condition());
        return t.context.create<I::WhileStmt>({}, *scope.loop, cond, scope.statement(loop.body()));
    });
    onStmt(A::ForStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto loop = s.as<A::ForStmt>();
        Translation scope(t.run, &t);
        const auto& init = scope.statement(loop.init());
        const auto& cond = scope.expression(loop.condition());
        const auto& step = scope.expression(loop.step());
        scope.loop = &t.context.create<I::LabelSymbol>({}, "for", t.localOwner);
        const auto& body = Translation(t.run, &scope).statement(loop.body());
        return t.context.create<I::ForStmt>({}, *scope.loop, init, cond, step, body);
    });
    onStmt(A::BreakStmt::kindName(), [](Translation& t, A::Stmt) -> const I::Stmt& {
        if (!t.loop) throw std::invalid_argument("Break outside loop");
        return t.context.create<I::BreakStmt>({}, *t.loop);
    });
    onStmt(A::ContinueStmt::kindName(), [](Translation& t, A::Stmt) -> const I::Stmt& {
        if (!t.loop) throw std::invalid_argument("Continue outside loop");
        return t.context.create<I::ContinueStmt>({}, *t.loop);
    });
}

}
}
