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

TEST_CASE_FIXTURE(SemanticFile, "Records.NamedFieldsKeepEvaluationOrder") {
    const auto& value = returned(translate(
        "func make() -> Pair { return Pair(y: next(), x: next()); } "
        "struct Pair { let x: Int; let y: Int; } "
        "func next() -> Int { return 1; }"));
    const auto& first = dynamic_cast<const IR::LetExpr&>(value);
    const auto& second = dynamic_cast<const IR::LetExpr&>(first.body);
    const auto& construct = dynamic_cast<const IR::ConstructExpr&>(second.body);
    CHECK(first.initializer.origin.column < second.initializer.origin.column);
    CHECK_EQ(first.variable.name, "y");
    CHECK_EQ(second.variable.name, "x");
    auto binding = [&](size_t i) {
        auto& load = dynamic_cast<const IR::LoadExpr&>(*construct.elements.at(i));
        return &dynamic_cast<const IR::LocalRefExpr&>(load.place).variable;
    };
    CHECK_EQ(binding(0), &second.variable);
    CHECK_EQ(binding(1), &first.variable);
}

TEST_CASE_FIXTURE(SemanticFile, "Records.TemporaryAndWritableProjections") {
    const auto& mod = translate(
        "func f() -> Int { let a = Box(Point(1)); a.p.x = 3; return Box(a.p).p.x; } "
        "struct Point { let x: Int; } struct Box { let p: Point; }");
    const auto& fn = dynamic_cast<const IR::FunctionDecl&>(*mod.members.front());
    const auto& write = dynamic_cast<const IR::ExprStmt&>(*fn.body->statements.at(1));
    const auto& dest = dynamic_cast<const IR::AssignExpr&>(write.expression).target;
    const auto& read = dynamic_cast<const IR::LoadExpr&>(returned(mod)).place;
    CHECK(dest.writable);
    CHECK(!read.writable);
    CHECK_EQ(&dynamic_cast<const IR::FieldRefExpr&>(dest).field,
             &dynamic_cast<const IR::FieldRefExpr&>(read).field);
}

TEST_CASE_FIXTURE(SemanticFile, "Records.InvalidConstructionAndWrites") {
    const std::string prefix = "struct P { let x: Int; } func f() -> Void { ";
    auto error = [&](const std::string& stmt) { return diagnostic(prefix + stmt + " }"); };
    CHECK(error("P();").find("Missing argument") != std::string::npos);
    CHECK(error("P(x: true);").find("type mismatch") != std::string::npos);
    CHECK(error("P(x: 1, x: 2);").find("Duplicate") != std::string::npos);
    CHECK(error("P(z: 1);").find("Unknown parameter") != std::string::npos);
    CHECK(error("P(1).x = 2;").find("Invalid assignment") != std::string::npos);
    CHECK(error("let p: const P = P(1); p.x = 2;").find("Invalid assignment") != std::string::npos);
    CHECK(diagnostic("struct C { let x: const Int; } func f() -> Void { let p = C(1); p.x = 2; }")
              .find("Invalid assignment") != std::string::npos);
    CHECK(diagnostic("struct P {} func P() -> Int { return 1; }").find("Duplicate") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Records.PointerBreaksValueCycles") {
    const auto& value = returned(translate(
        "func make() -> Node { return Node(7, null); } "
        "struct Node { let value: Int; let next: *const Node; }"));
    const auto& node = dynamic_cast<const IR::ConstructExpr&>(value);
    const auto& next = dynamic_cast<const IR::NullConstant&>(*node.elements.at(1));
    const auto& pointer = dynamic_cast<const IR::PointerType&>(next.type);
    CHECK_EQ(&pointer.element, &node.type);
    CHECK(!pointer.writable);
    CHECK(diagnostic("struct A { let x: [B; 2]; } struct B { let a: A; }")
              .find("Recursive value") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Records.ArrayField") {
    const auto& mod = translate(
        "func f() -> Int { let p = Row([1, 2]); p.items[0] = 3; return p.items[1]; } "
        "struct Row { let items: [Int; 2]; }");
    const auto& load = dynamic_cast<const IR::LoadExpr&>(returned(mod));
    const auto& index = dynamic_cast<const IR::IndexExpr&>(load.place);
    const auto& field = dynamic_cast<const IR::FieldRefExpr&>(index.object);
    CHECK_EQ(dynamic_cast<const IR::ArrayType&>(field.type).length, 2u);
    CHECK_EQ(&index.type, &IR::TypeContext(ctx).integer(32));
    CHECK(index.writable);
    CHECK(diagnostic("func bad() -> Int { let a = [1, 2]; return a[2]; }")
              .find("out of bounds") != std::string::npos);
    CHECK(diagnostic("func bad() -> Void { let a: [Int; 2] = [1]; }")
              .find("length mismatch") != std::string::npos);
    CHECK(diagnostic("func bad() -> Void { let a = [1, true]; }")
              .find("element type mismatch") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Records.PackageTypeIdentity") {
    auto compile = [&](std::string app) {
        return pass.translatePackage(ctx, "app", [&](const auto& name) {
            if (name == "app") return parse(app).node();
            return parse("struct P { let x: Int; } func get(p: P) -> Int { return p.x; }").node();
        });
    };
    auto modules = compile("import left; func f() -> Int { let p: P = P(1); return p.x; }");
    const auto& field = dynamic_cast<const IR::FieldRefExpr&>(
        dynamic_cast<const IR::LoadExpr&>(returned(*modules.at("app"))).place);
    const auto& decl = dynamic_cast<const IR::StructDecl&>(*modules.at("left")->members.front());
    CHECK_EQ(&field.field, decl.fields.front());
    const std::string imports = "import left; import right; ";
    CHECK_EQ(compile(imports + "func f() -> Int { return left.get(left.P(1)); }").size(), 3u);
    CHECK_THROWS(compile(imports + "func f() -> Int { return left.get(right.P(1)); }"));
    CHECK_EQ(compile(imports + "func f(p: left.P) -> left.P { return p; }").size(), 3u);
    CHECK_THROWS(compile(imports + "func f(p: P) -> Int { return p.x; }"));
}

TEST_CASE_FIXTURE(SemanticFile, "Records.ContextualDefaultsAndByteRange") {
    const auto& result = returned(translate(
        "func f() -> Node { return Node(); } "
        "struct Node { let tag: Byte = 255; let next: *Node = null; }"));
    const auto& node = dynamic_cast<const IR::ConstructExpr&>(result);
    const auto& tag = dynamic_cast<const IR::IntegerConstant&>(*node.elements.at(0));
    CHECK_EQ(tag.value, 255);
    CHECK_EQ(&tag.type, &IR::TypeContext(ctx).integer(8, false));
    CHECK(dynamic_cast<const IR::NullConstant*>(node.elements.at(1)) != nullptr);
    CHECK(diagnostic("struct S { let tag: Byte = 256; }").find("out of range") != std::string::npos);
    CHECK(diagnostic("struct S { let a: Bool = 1; }").find("Default type") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Arrays.NestedAndEmpty") {
    const auto& expr = returned(translate(
        "func f() -> Int { let a: [[Int; 2]; 1] = [[1, 2]]; return a[0, 1]; }"));
    const auto& outer = dynamic_cast<const IR::IndexExpr&>(dynamic_cast<const IR::LoadExpr&>(expr).place);
    CHECK(dynamic_cast<const IR::IndexExpr*>(&outer.object) != nullptr);
    const auto& empty = returned(translate("func f() -> [Int; 0] { return []; }"));
    CHECK(dynamic_cast<const IR::ArrayExpr&>(empty).elements.empty());
    CHECK(diagnostic("func f() -> Int { let a = [1]; return a[-1]; }").find("out of bounds") != std::string::npos);
    CHECK(diagnostic("func f() -> Int { let a = [1]; return a[true]; }").find("integer index") != std::string::npos);
}
}
