#include "FixtureGrammar.h"
#include "Translater/IRTranslate.h"
#include <zeroerr.h>

namespace {
using namespace Elite;

struct SemanticFile {
    IR::IRContext ctx;
    Translater::IRTranslate pass;

    AST::Program parse(std::string_view input) {
        static const auto parser = fixtures::compile();
        return AST::Program(parser.parse(input));
    }
    const IR::Module& translate(std::string_view input) {
        return pass.translate(ctx, parse(input), "example");
    }
    const IR::ValueExpr& returned(const IR::Module& mod) {
        const auto& fn = dynamic_cast<const IR::FunctionDecl&>(*mod.members.at(0));
        const auto& ret = dynamic_cast<const IR::ReturnStmt&>(*fn.body->statements.back());
        if (!ret.result) throw std::logic_error("expected a value");
        return *ret.result;
    }
    std::string diagnostic(std::string_view input) {
        auto tree = parse(input);
        try {
            pass.translate(ctx, tree, "example");
        } catch (const std::invalid_argument& error) {
            return error.what();
        }
        return {};
    }
};

TEST_CASE_FIXTURE(SemanticFile, "Semantic.NestedFieldIdentity") {
    const auto& module = translate(
        "func get(p: Box) -> Int { return p.point.x; }\n"
        "struct Box { let point: Point; }\n"
        "struct Point { let x: Int; }");
    const auto& load = dynamic_cast<const IR::LoadExpr&>(returned(module));
    const auto& x = dynamic_cast<const IR::FieldRefExpr&>(load.place);
    const auto& point = dynamic_cast<const IR::FieldRefExpr&>(x.object);
    const auto& boxDecl = dynamic_cast<const IR::StructDecl&>(*module.members.at(1));
    const auto& pointDecl = dynamic_cast<const IR::StructDecl&>(*module.members.at(2));
    CHECK_EQ(&point.field, boxDecl.fields.at(0));
    CHECK_EQ(&x.field, pointDecl.fields.at(0));
    CHECK(!x.writable);
    CHECK_EQ(&load.type, &x.field.type);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.FieldValidation") {
    CHECK(diagnostic("struct P { let x: Int; let x: Int; }").find("Duplicate field") != std::string::npos);
    CHECK(diagnostic("struct A { let b: B; } struct B { let a: A; }").find("Recursive") != std::string::npos);
    CHECK_EQ(diagnostic("struct P {}\nfunc f(p: P) -> Int {\n  return p.x;\n}"),
             "3:12: Unknown field: P.x");
    CHECK_EQ(diagnostic("func f(p: Missing) -> Int { return 0; }"), "1:11: Unknown type: Missing");
    CHECK(diagnostic("struct P { let x: Int; } func f(p: P) -> Void { p.x = 1; }")
              .find("Invalid assignment") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.ExplicitArgumentsEvaluateInSourceOrder") {
    const auto& result = returned(translate(
        "func main() -> Int { return sub(b: next(), a: next()); }\n"
        "func sub(a: Int, b: Int) -> Int { return a - b; }\n"
        "func next() -> Int { return 1; }"));
    const auto& first = dynamic_cast<const IR::LetExpr&>(result);
    const auto& second = dynamic_cast<const IR::LetExpr&>(first.body);
    CHECK_EQ(first.variable.name, "b");
    CHECK_EQ(second.variable.name, "a");
    CHECK(first.initializer.origin.column < second.initializer.origin.column);
    const auto& call = dynamic_cast<const IR::DirectCallExpr&>(second.body);
    auto argument = [&](std::size_t i) {
        const auto& load = dynamic_cast<const IR::LoadExpr&>(*call.arguments.at(i));
        return &dynamic_cast<const IR::LocalRefExpr&>(load.place).variable;
    };
    CHECK_EQ(argument(0), &second.variable);
    CHECK_EQ(argument(1), &first.variable);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.FloatDefault") {
    const auto& value = returned(translate(
        "func main() -> Float { return scale(2.5); }\n"
        "func scale(x: Float, factor: Float = 1.0) -> Float { return x * factor; }"));
    const auto& call = dynamic_cast<const IR::DirectCallExpr&>(value);
    CHECK_EQ(dynamic_cast<const IR::FloatConstant&>(*call.arguments.at(1)).value, 1.0);
    CHECK_EQ(&call.arguments.at(0)->type, &call.type);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.InvalidArguments") {
    const std::string f = "func f(x: Int) -> Int { return x; } ";
    CHECK(diagnostic(f + "func g() -> Int { return f(y: 1); }").find("Unknown parameter") != std::string::npos);
    CHECK(diagnostic(f + "func g() -> Int { return f(1, x: 2); }").find("Duplicate argument") != std::string::npos);
    CHECK(diagnostic("func f(x: Int = true) -> Int { return x; }").find("Default type") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.SpliceKeepsCallerSource") {
    const auto& result = returned(translate(
        "macro identity(x) { return quote { $(x) }; }\n"
        "func f() -> Int {\n"
        "  return @identity(42);\n"
        "}"));
    CHECK_EQ(result.origin.line, 3u);
    CHECK_EQ(result.origin.column, 20u);
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(result).value, 42);
    CHECK_EQ(diagnostic("func f() -> Int {\n  return 1 + missing;\n}"),
             "2:14: Unbound variable: missing");
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.CleanupActivationAndExitOrder") {
    const auto& mod = translate(
        "func run(ok: Bool) -> Void {\n"
        "  defer close(1);\n"
        "  if (ok) { return; }\n"
        "  defer close(2);\n"
        "  while (ok) {\n"
        "    defer close(3);\n"
        "    if (ok) { break; }\n"
        "    if (ok) { continue; }\n"
        "    return;\n"
        "  }\n"
        "}\n"
        "func close(x: Int) -> Void {}");
    const auto& fn = dynamic_cast<const IR::FunctionDecl&>(*mod.members.at(0));
    const auto& stmts = fn.body->statements;
    const auto& first = dynamic_cast<const IR::CleanupStmt&>(*stmts.at(0));
    const auto& second = dynamic_cast<const IR::CleanupStmt&>(*stmts.at(2));
    auto branch = [](const IR::Stmt* stmt) {
        const auto& cond = dynamic_cast<const IR::IfStmt&>(*stmt);
        return dynamic_cast<const IR::BlockStmt&>(cond.thenBranch).statements.at(0);
    };
    const auto& early = dynamic_cast<const IR::ReturnStmt&>(*branch(stmts.at(1)));
    const auto& loop = dynamic_cast<const IR::WhileStmt&>(*stmts.at(3));
    const auto& body = dynamic_cast<const IR::BlockStmt&>(loop.body);
    const auto& third = dynamic_cast<const IR::CleanupStmt&>(*body.statements.at(0));
    const auto& stop = dynamic_cast<const IR::BreakStmt&>(*branch(body.statements.at(1)));
    const auto& next = dynamic_cast<const IR::ContinueStmt&>(*branch(body.statements.at(2)));
    const auto& last = dynamic_cast<const IR::ReturnStmt&>(*body.statements.at(3));
    CHECK_EQ(&first.region, &second.region);
    CHECK_NE(&first.region, &third.region);
    const IR::Cleanups outer{&second, &first};
    const IR::Cleanups iteration{&third};
    const IR::Cleanups all{&third, &second, &first};
    CHECK(early.onExit == IR::Cleanups{&first});
    CHECK(fn.body->onFallthrough == outer);
    CHECK(stop.onExit == iteration);
    CHECK(next.onExit == iteration);
    CHECK(body.onFallthrough == iteration);
    CHECK(last.onExit == all);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.CleanupDoesNotTransferControl") {
    CHECK(diagnostic("func f() -> Void { defer return; }").find("defer") != std::string::npos);
    CHECK(diagnostic("func f() -> Void { defer 42; }").find("Void") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.MainRegistersCleanupBeforeImplicitReturn") {
    const auto& mod = pass.translateMain(ctx, parse("let x = 0; defer x = 1;"));
    const auto& main = dynamic_cast<const IR::FunctionDecl&>(*mod.members.at(0));
    const auto& code = main.body->statements;
    const auto& ret = dynamic_cast<const IR::ReturnStmt&>(*code.back());
    REQUIRE_EQ(ret.onExit.size(), 1u);
    CHECK_EQ(static_cast<const IR::Stmt*>(ret.onExit.front()), code.at(1));
}
}
