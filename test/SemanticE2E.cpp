#include "FixtureGrammar.h"
#include "Translater/IRTranslate.h"
#include <zeroerr.h>
#include <algorithm>
#include <cstddef>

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
        auto first = std::find_if(mod.members.begin(), mod.members.end(), [](const auto* member) {
            return dynamic_cast<const IR::FunctionDecl*>(member) != nullptr;
        });
        if (first == mod.members.end()) throw std::logic_error("expected a function");
        const auto& fn = dynamic_cast<const IR::FunctionDecl&>(**first);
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

TEST_CASE_FIXTURE(SemanticFile, "Value blocks enforce scope, branch types and writable updates") {
    CHECK(diagnostic("func f() -> Int { return if (1) { 42 } else { 0 }; }").find("conditional") != std::string::npos);
    CHECK(diagnostic("func f() -> Int { return if (true) { 42 } else { false }; }").find("conditional") != std::string::npos);
    CHECK(diagnostic("func f() -> Int { let x = { 42; }; return x; }").find("Void") != std::string::npos);
    CHECK(diagnostic("func f() -> Int { let p = { let x = 42; &x }; return *p; }").find("block-local") != std::string::npos);
    CHECK(diagnostic("func f() -> Int { let x: const Int = 42; return ++x; }").find("assignment") != std::string::npos);
    CHECK(diagnostic("func f() -> Int { return { return 1; 42 }; }").find("tail expression") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Generic records share concrete types through the direct AST API") {
    CHECK(diagnostic(R"(
        struct Cell(T: Type) { let data: T; }
        func unwrap(c: Cell(Int)) -> Int { return c.data; }
        func f() -> Int { return unwrap(Cell(Int)(42)); }
    )").empty());
    CHECK(diagnostic("struct Pair(T: Type, T: Type) { let first: T; }").find("Duplicate type parameter") != std::string::npos);
    CHECK(diagnostic("specialize X = Missing(Int);").find("Unknown record template") != std::string::npos);
    CHECK(diagnostic("struct X(T: Type) { let x: T; } func f() -> X(Bool) { return X(Int)(1); }").size() > 0);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.RuntimeGenerics") {
    auto rejects = [&](std::string_view code, std::string_view reason) {
        CHECK(diagnostic(code).find(reason) != std::string::npos);
    };
    rejects("func bad(T: Type, x: T) -> T { return x + x; }", "Expected equal numeric types");
    rejects("func bad(T: Type, x: T) -> T { return 42; }", "does not match runtime T");
    rejects("func bad(T: Type, x: T) -> T { if (T == Int) { return x; } return x + x; }",
            "Expected equal numeric types");
    rejects("func id(T: Type, x: T) -> T { return x; } func f() -> Int { return id(Int, true); }",
            "Generic argument type mismatch");
    rejects("func id(T: Type, x: T) -> T { return x; } func f() -> Int { return id(Void, 1); }",
            "plain copyable");
    rejects("func id(T: Type, x: T) -> T { return x; } func f() -> Int { return id(3, 1); }",
            "Expected a compile-time Type");
}

TEST_CASE_FIXTURE(SemanticFile, "Slices check endpoints and produce strings or borrowed views") {
    auto& text = returned(translate(R"(func f() -> string { return eval("Elite"[1:4]); })"));
    CHECK_EQ(dynamic_cast<const IR::StringConstant&>(text).value, "lit");
    auto& array = returned(translate("func f(a: [Int; 4], i: Int) -> Int { return len(a[i:]); }"));
    auto& slice = dynamic_cast<const IR::SliceExpr&>(dynamic_cast<const IR::UnaryExpr&>(array).operand);
    CHECK(slice.type.kind == IR::TypeKind::Slice);
    CHECK(!diagnostic("func f() -> [Int;] { let a = [1, 2]; return a[:]; }").empty());
    CHECK(!diagnostic("func f() -> Void { let a = [1, 2]; delete[] a[:]; }").empty());
    CHECK(slice.lower != nullptr);
    CHECK(slice.upper == nullptr);
    auto rejects = [&](std::string expr, std::string error) {
        auto message = diagnostic("func f() -> Void { let a = [1, 2]; let s = " + expr + "; }");
        CHECK(message.find(error) != std::string::npos);
    };
    rejects("a[2:1]", "Reversed slice bounds");
    rejects("a[-1:]", "Negative slice bound");
    rejects("a[:3]", "Slice bound out of range");
    rejects("a[true:]", "integer slice bound");
    rejects(R"("ab"[3:])", "Slice bound out of range");
    rejects("1[:]", "Slicing requires");
}

TEST_CASE_FIXTURE(SemanticFile, "String constants, byte access and invalid operations") {
    auto& result = returned(translate(R"(
        func f() -> Int {
            const s = " A" + "B ";
            return eval(len(s) + Int(s[1]));
        }
    )"));
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(result).value, 69);
    CHECK_THROWS(parse(R"(return "a\0b";)"));
    CHECK_THROWS(parse(R"(return "bad\q";)"));
    CHECK_THROWS(translate(R"(func f(s: String) -> Void { s[0] = 1; })"));
    CHECK_THROWS(translate(R"(func f(s: String) -> String { return s + 1; })"));
    CHECK_THROWS(translate(R"(func f(s: String) -> Byte { return s[-1]; })"));
    CHECK_THROWS(translate(R"(func f(s: String) -> Byte { return s[true]; })"));
    CHECK_THROWS(translate(R"(func f() -> Int { return len(1); })"));
    CHECK(diagnostic(R"(func f() -> Byte { return "ab"[2]; })").find("String index out of bounds") != std::string::npos);
    CHECK(diagnostic("func len(x: Int) -> Int { return x; } func f() -> Int { return len(1); }").empty());
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.LexicalBindings") {
    auto rejects = [&](std::string_view code, std::string_view message) {
        auto error = diagnostic(code);
        CHECK(error.find(message) != std::string::npos);
    };
    rejects("func f(x: Int) -> Int { const x = 1; return x; }", "Duplicate constant: x");
    rejects("func f() -> Int { const x = 1; let x = 2; return x; }", "Duplicate variable: x");
    rejects("func f() -> Int { let x = x; return x; }", "Unbound variable: x");
    rejects("func f() -> Int { if (true) { let x = 1; } return x; }", "Unbound variable: x");
    rejects("func f() -> Int { for (let i = 0; i < 3; i++) {} return i; }", "Unbound variable: i");
    rejects("macro m(x) { let x = 1; return x; } func f() -> Int { return @m(2); }",
            "Duplicate variable: x");
    CHECK(diagnostic("func f() -> Int { const x = 7; let g: Fn(Int, Int) = (x: Int) => x; return g(42); }").empty());
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.EnumMatch") {
    const auto& result = returned(translate(
        "func f(x: E) -> Int { return match x { E.A => 1, E.B => 2 }; } enum E { A, B }"));
    const auto& match = dynamic_cast<const IR::MatchExpr&>(result);
    CHECK(diagnostic("func f(x: Int64) -> Int { return match x { -1 => 1, _ => 2 }; }").empty());
    CHECK_EQ(match.cases.size(), 2u);
    CHECK_EQ(dynamic_cast<const IR::EnumConstant&>(*match.cases.at(1).pattern).tag, 1u);
    CHECK(&match.cases.at(0).pattern->type == &match.subject.type);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.EnumMatchDiagnostics") {
    const std::string prefix = "enum E { A, B } enum F { A } func f(x: E) -> Int { return match x { ";
    auto error = [&](std::string arms) { return diagnostic(prefix + arms + " }; }"); };
    CHECK(error("E.A => 1").find("missing B") != std::string::npos);
    CHECK(error("E.A => 1, E.A => 2").find("Duplicate match") != std::string::npos);
    CHECK(error("F.A => 1, _ => 2").find("type mismatch") != std::string::npos);
    CHECK(error("E.C => 1, _ => 2").find("Unknown enum variant") != std::string::npos);
    CHECK(error("_ => 1, E.A => 2").find("Wildcard") != std::string::npos);
    CHECK(error("x => 1, _ => 2").find("constant match") != std::string::npos);
    CHECK(error("E.A => true, _ => 2").find("result types") != std::string::npos);
    CHECK(diagnostic("enum E { A, A }").find("Duplicate enum variant") != std::string::npos);
    CHECK(diagnostic("enum E { A } struct E {}").find("Duplicate type") != std::string::npos);
}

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

TEST_CASE_FIXTURE(SemanticFile, "Semantic.EnumPackageIdentity") {
    auto compile = [&](std::string pattern) {
        return pass.translatePackage(ctx, "app", [&](const auto& name) {
            if (name != "app") return parse("enum E { A }").node();
            return parse("import left; import right; func f(x: left.E) -> Int { return match x { "
                         + pattern + " => 1 }; }").node();
        });
    };
    CHECK_EQ(compile("left.E.A").size(), 3u);
    CHECK_THROWS(compile("right.E.A"));
    CHECK_THROWS(compile("E.A"));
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
    auto reflected = compile(imports + "func f() -> Int { return sizeOf(left.P); }");
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(returned(*reflected.at("app"))).value, 4);
    CHECK_THROWS(compile(imports + "func f() -> Int { return sizeOf(P); }"));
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
TEST_CASE_FIXTURE(SemanticFile, "Semantic.FunctionArgumentsReturnsAndCalls") {
    auto& mod = translate(R"(
        func main() -> Int { let f: Fn(Int, Int) = inc; return choose(f)(4); }
        func choose(f: Fn(Int, Int)) -> Fn(Int, Int) { return f; }
        func inc(x: Int) -> Int { return x + 1; }
        func apply(f: Fn(Int, Int), x: Int) -> Int { return f(x); }
    )");
    const auto& call = dynamic_cast<const IR::IndirectCallExpr&>(returned(mod));
    const auto& choose = dynamic_cast<const IR::DirectCallExpr&>(call.callee);
    CHECK_EQ(choose.function.name, "choose");
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(*call.arguments.at(0)).value, 4);
    auto& fn = dynamic_cast<const IR::FunctionDecl&>(*mod.members.at(0));
    auto& local = dynamic_cast<const IR::VariableDeclStmt&>(*fn.body->statements.front());
    CHECK_EQ(dynamic_cast<const IR::FunctionRefExpr&>(*local.initializer).function.name, "inc");
    CHECK_THROWS(translate("func f(g: Fn(Int, Int)) -> Int { return g(true); }"));
    CHECK_THROWS(translate("func f(g: Fn(Int, Int)) -> Int { return g(); }"));
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.ComputedTypeInSignatureAndLocal") {
    auto& mod = translate(R"(
        func main(x: identity(Int)) -> identity(Int) {
            let T: Type = identity(Int);
            let y: T = x;
            return y;
        }
        func identity(E: Type) -> Type { let U = E; return U; }
    )");
    REQUIRE_EQ(mod.members.size(), 1u);
    auto& fn = dynamic_cast<const IR::FunctionDecl&>(*mod.members.front());
    CHECK_EQ(fn.body->statements.size(), 2u);
    CHECK_EQ(&returned(mod).type, fn.function.signature.parameters.at(0));
    CHECK_THROWS(translate("func bad() -> Type { return 1; } func f() -> bad() { return 0; }"));
    CHECK_THROWS(translate("func loop() -> Type { return loop(); } func f() -> loop() { return 0; }"));
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.SyntaxCompositionKeepsOuterBinding") {
    auto& mod = translate(R"(
        func wrap(s: Syntax) -> Syntax { return quote { $(s) + 1 }; }
        func pass(s: Syntax) -> Syntax { let saved = s; return saved; }
        func main() -> Int {
            let x = 42;
            let body: Syntax = pass(wrap(quote { x }));
            { let x = 0; return $(body); }
        }
    )");
    REQUIRE_EQ(mod.members.size(), 1u);
    auto& fn = dynamic_cast<const IR::FunctionDecl&>(*mod.members.front());
    auto& outer = dynamic_cast<const IR::VariableDeclStmt&>(*fn.body->statements.front());
    auto& inner = dynamic_cast<const IR::BlockStmt&>(*fn.body->statements.back());
    auto& ret = dynamic_cast<const IR::ReturnStmt&>(*inner.statements.back());
    auto& sum = dynamic_cast<const IR::BinaryExpr&>(*ret.result);
    auto& load = dynamic_cast<const IR::LoadExpr&>(sum.left);
    CHECK_EQ(&dynamic_cast<const IR::LocalRefExpr&>(load.place).variable, &outer.variable);
    CHECK_THROWS(translate("func f() -> Int { let T = Int; return $(T); }"));
    CHECK_THROWS(translate("func f() -> Int { let s = quote { 1 }; return s; }"));
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.TypeDirectedFunctionGenerator") {
    auto& mod = translate(R"(
        func identity(E: Type) -> Type { return E; }
        func encoder(E: Type) -> Fn(E, identity(E)) {
            let U = identity(E);
            return (x: E) => x;
        }
        let T = identity(Int);
        let encode = encoder(T);
        func main() -> T {
            return encode(300);
        }
    )");
    REQUIRE_EQ(mod.members.size(), 2u);
    auto& call = dynamic_cast<const IR::IndirectCallExpr&>(returned(mod));
    auto& ref = dynamic_cast<const IR::FunctionRefExpr&>(call.callee);
    CHECK_EQ(&ref.function, &mod.members.back()->symbol);
    CHECK_EQ(&ref.function.signature.result, ref.function.signature.parameters.at(0));
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(*call.arguments.at(0)).value, 300);
    CHECK_THROWS(translate("func f() -> Fn(Int, Int) { return (x: Bool) => x; }"));
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.ClosureBindings") {
    const auto& mod = translate(
        "func make(n: Int) -> Fn(Int, Int) { return (x: Int) => n + x + n; }");
    const auto& closure = dynamic_cast<const IR::ClosureExpr&>(returned(mod));
    const auto& body = dynamic_cast<const IR::FunctionDecl&>(*mod.members.back());
    CHECK(&closure.function == &body.function);
    CHECK_EQ(closure.elements.size(), 1u);
    REQUIRE_EQ(body.captures.size(), 1u);
    CHECK_EQ(body.captures.front()->name, "n");
    CHECK(!body.captures.front()->writable);
    CHECK_EQ(body.parameters.size(), 1u);
    CHECK_THROWS(translate("func make() -> Fn(Int) { let n = 0; return () => n++; }"));
    CHECK_THROWS(translate("func make() -> Fn(Int) { return () => missing; }"));
    const auto& shadow = translate("func make(n: Int) -> Fn(Int, Int) { return (n: Int) => n; }");
    CHECK(dynamic_cast<const IR::FunctionRefExpr*>(&returned(shadow)) != nullptr);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.TypedLambdaArgument") {
    auto& mod = translate(R"(
        func main() -> Int { return apply((x: Int) => x + 1, 2); }
        func apply(f: Fn(Int, Int), x: Int) -> Int { return f(x); }
    )");
    auto& call = dynamic_cast<const IR::DirectCallExpr&>(returned(mod));
    CHECK_EQ(&call.arguments.at(0)->type, call.function.signature.parameters.at(0));
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.TypeValuesAsConversionTargets") {
    IR::TypeContext types(ctx);
    for (std::string form : {"cast(U, x)", "U(x)", "Int64(x)", "cast(wide(Int), x)", "wide(Int)(x)"}) {
        auto& mod = translate("func main(x: Int) -> Int64 { let U = wide(Int); return " + form +
                              "; } func wide(T: Type) -> Type { return Int64; }");
        auto& cast = dynamic_cast<const IR::ConversionExpr&>(returned(mod));
        CHECK(cast.operation == IR::Conversion::Numeric);
        CHECK_EQ(&cast.type, &types.integer(64));
        CHECK_EQ(&cast.operand.type, &types.integer(32));
    }
    CHECK_THROWS(translate("func f(x: Int) -> Int { return cast(x, 1); }"));
    CHECK_THROWS(translate("func f() -> Int { return cast(Int); }"));
    CHECK_THROWS(translate("func f() -> Int { return Int(1, 2); }"));
    CHECK_THROWS(translate("func f() -> Int { return Int(true); }"));
    CHECK_THROWS(translate("func f() -> Int { return cast(quote { 1 }, 2); }"));
    CHECK_THROWS(parse("return cast<Int>(x);"));
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.CastCanBeShadowed") {
    auto& mod = translate("func main() -> Int { return cast(42); } func cast(x: Int) -> Int { return x; }");
    CHECK_EQ(dynamic_cast<const IR::DirectCallExpr&>(returned(mod)).function.name, "cast");
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.DirectInitializationResolvesComputedType") {
    auto& mod = translate(R"(
        func wireType(E: Type) -> Type { return Int64; }
        func main(x: Int) -> Int64 {
            let E = Int;
            wireType(E) name(x);
            return name;
        }
    )");
    auto& fn = dynamic_cast<const IR::FunctionDecl&>(*mod.members.at(0));
    auto& decl = dynamic_cast<const IR::VariableDeclStmt&>(*fn.body->statements.at(0));
    auto& cast = dynamic_cast<const IR::ConversionExpr&>(*decl.initializer);
    IR::TypeContext types(ctx);
    CHECK_EQ(&decl.variable.type, &types.integer(64));
    CHECK_EQ(&cast.type, &decl.variable.type);
    CHECK_EQ(&cast.operand.type, &types.integer(32));
    auto& load = dynamic_cast<const IR::LoadExpr&>(returned(mod));
    CHECK_EQ(&dynamic_cast<const IR::LocalRefExpr&>(load.place).variable, &decl.variable);
    CHECK_THROWS(translate("func f() -> Int { Int x(); return x; }"));
    CHECK_THROWS(translate("func f() -> Int { Int x(1, 2); return x; }"));
    CHECK_THROWS(translate("func f() -> Int { Int x(true); return x; }"));
    CHECK_THROWS(translate("func f() -> Int { let x = 1; Int x(2); return x; }"));
    CHECK_THROWS(translate("func f() -> Int { unknown(Int) x(2); return x; }"));
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.DirectInitializationInLoopAndFunctionValue") {
    auto& mod = translate(R"(
        func f() -> Int {
            Fn(Int, Int) next((x: Int) => x + 1);
            for (Int i(0); i < 3; i = next(i)) {}
            return next(4);
        }
    )");
    CHECK(dynamic_cast<const IR::IndirectCallExpr*>(&returned(mod)) != nullptr);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.PostTestAndPostfix") {
    const auto& mod = translate(
        "func f() -> Int { let i = 0; do { i++; } while (false); "
        "do { continue; } until (true); return i--; }");
    const auto& fn = dynamic_cast<const IR::FunctionDecl&>(*mod.members.at(0));
    const auto& body = fn.body->statements;
    using Loop = IR::WhileStmt;
    CHECK(dynamic_cast<const Loop&>(*body.at(1)).test == Loop::Test::DoWhile);
    CHECK(dynamic_cast<const Loop&>(*body.at(2)).test == Loop::Test::DoUntil);
    CHECK(dynamic_cast<const IR::PostfixExpr&>(returned(mod)).operation == IR::BinaryOp::Subtract);
    CHECK(diagnostic("func f() -> Void { let b = true; b++; }").find("writable numeric") != std::string::npos);
    CHECK(diagnostic("func f() -> Void { do {} until (1); }").find("Expected Bool") != std::string::npos);
}
TEST_CASE_FIXTURE(SemanticFile, "Numbers.AllWidthsAndBoundaries") {
    IR::TypeContext types(ctx);
    for (auto width : {8u, 16u, 32u, 64u}) {
        for (bool sign : {true, false}) {
            auto name = (sign ? "Int" : "UInt") + std::to_string(width);
            auto source = "func f() -> " + name + " { return ";
            auto max = UINT64_MAX >> (64 - width + (sign ? 1 : 0));
            auto& value = returned(translate(source + std::to_string(max) + "; }"));
            CHECK_EQ(&value.type, &types.integer(width, sign));
            if (max == UINT64_MAX)
                CHECK_EQ(dynamic_cast<const IR::UnsignedConstant&>(value).value, UINT64_MAX);
            else
                CHECK_THROWS(translate(source + std::to_string(max + 1) + "; }"));
            if (sign) {
                auto& min = returned(translate(source + "-" + std::to_string(max + 1) + "; }"));
                CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(min).value, -static_cast<int64_t>(max) - 1);
                CHECK_THROWS(translate(source + "-" + std::to_string(max + 2) + "; }"));
            } else {
                CHECK_THROWS(translate(source + "-1; }"));
            }
        }
    }
    CHECK_THROWS(translate("func f() -> UInt64 { return 18446744073709551616; }"));
    auto& f = returned(translate("func f() -> Float32 { return 0.1; }"));
    CHECK_EQ(&f.type, &types.floating(32));
    CHECK_EQ(dynamic_cast<const IR::FloatConstant&>(f).value, static_cast<double>(0.1f));
    CHECK_EQ(&returned(translate("func f() -> Float64 { return 0.1; }")).type, &types.floating(64));
    CHECK_THROWS(translate("func f() -> Float32 { return 9999999999999999999999999999999999999999.0; }"));
    CHECK_THROWS(translate("struct UInt16 {}"));
    CHECK_EQ(&returned(translate("func f(x: Float32) -> Float32 { return x + 1.5; }")).type, &types.floating(32));
    CHECK_EQ(&returned(translate("func f(x: UInt16) -> UInt16 { return 2 * x; }")).type, &types.integer(16, false));
    CHECK_THROWS(translate("func f(x: UInt16, y: Int16) -> UInt16 { return x + y; }"));
}

TEST_CASE_FIXTURE(SemanticFile, "Reflection.NativeLayoutAndFields") {
    struct Packet { uint8_t tag; uint32_t id; uint16_t data[3]; };
    std::string prefix = "struct Packet { let tag: Byte; let id: const UInt32; let data: [UInt16; 3]; } ";
    auto query = [&](std::string expr) {
        auto& result = returned(translate(prefix + "func f() -> Int { return " + expr + "; }"));
        return dynamic_cast<const IR::IntegerConstant&>(result).value;
    };
    auto& array = returned(translate(prefix + "let N = sizeOf(Packet); "
        "func f(x: [Byte; N]) -> Int { return sizeOf(typeOf(x)); }"));
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(array).value, sizeof(Packet));
    CHECK_EQ(query("sizeOf(Packet)"), sizeof(Packet));
    CHECK_EQ(query("alignOf(Packet)"), alignof(Packet));
    CHECK_EQ(query("fieldCount(Packet)"), 3);
    CHECK_EQ(query("fields(Packet).length"), 3);
    CHECK_EQ(query("fields(Packet)[1].offset"), offsetof(Packet, id));
    CHECK_EQ(query("fields(Packet)[2].offset"), offsetof(Packet, data));
    CHECK_EQ(query("sizeOf(fields(Packet)[2].type)"), 6);
    auto& result = returned(translate(prefix + "func f() -> String { let fs = fields(Packet); return fs[1].name; }"));
    CHECK_EQ(dynamic_cast<const IR::StringConstant&>(result).value, "id");
    auto& flag = returned(translate(prefix + "func f() -> Bool { return fields(Packet)[1].writable; }"));
    CHECK(!dynamic_cast<const IR::BoolConstant&>(flag).value);
    CHECK_THROWS(query("fields(Packet)[3].offset"));
    CHECK_THROWS(query("fieldCount(Int)"));
    CHECK_THROWS(query("sizeOf(Void)"));
    CHECK_THROWS(query("sizeOf(1)"));
}

TEST_CASE_FIXTURE(SemanticFile, "Reflection.TypeIdentityAndComposition") {
    auto& tag = returned(translate("enum E { A, B } func f() -> Int { return sizeOf(E); }"));
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(tag).value, 4);
    auto& shape = returned(translate("func f(x: [UInt16; 2, 3]) -> String { return typeName(typeOf(x)); }"));
    CHECK_EQ(dynamic_cast<const IR::StringConstant&>(shape).value, "[UInt16; 2, 3]");
    auto& mod = translate(R"(
        struct Item { let id: UInt16; }
        func first(T: Type) -> Type { let fs = fields(T); return fs[0].type; }
        let Key = first(Item);
        func f(x: Key) -> String { let U = typeOf(x); return typeName(U); }
    )");
    auto& result = returned(mod);
    CHECK_EQ(dynamic_cast<const IR::StringConstant&>(result).value, "UInt16");
    auto& bits = returned(translate("func f() -> Int { return bitWidth(Float32); }"));
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(bits).value, 32);
    auto& pred = returned(translate("func f() -> Bool { return isSigned(UInt64); }"));
    CHECK(!dynamic_cast<const IR::BoolConstant&>(pred).value);
    auto& pointer = returned(translate("func f(p: *const Int) -> Int { return sizeOf(typeOf(p)); }"));
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(pointer).value, sizeof(void*));
}

TEST_CASE_FIXTURE(SemanticFile, "Eval.FoldsOrdinaryFunctionsBeforeCodegen") {
    const auto& mod = translate(R"(
        const width: Int = eval(square(4));
        func main() -> Int {
            const n = 5;
            return eval(width + sum(n) + factorial(3));
        }
        func square(x: Int) -> Int { return x * x; }
        func sum(n: Int) -> Int {
            let total = 0;
            for (let i = 0; i <= n; i++) {
                if (i == 0) { continue; }
                total = total + i;
            }
            return total;
        }
        func factorial(n: Int) -> Int {
            if (n <= 1) { return 1; }
            return n * factorial(n - 1);
        }
    )");
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(returned(mod)).value, 37);
}

TEST_CASE_FIXTURE(SemanticFile, "Eval.ScalarSemantics") {
    const auto& mod = translate(R"(
        func main() -> Int {
            const n = 2;
            let data: [Int; n + 1] = [1, 2, 3];
            const ok = true || (1 / 0 == 0);
            return eval(calculate(ok));
        }
        func calculate(ok: Bool) -> Int {
            let i = 0;
            do { defer i = i + 1; } until (i == 3);
            if (ok) { return Int(2.5 * 4.0) + i; }
            return 0;
        }
    )");
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(returned(mod)).value, 13);
}

TEST_CASE_FIXTURE(SemanticFile, "Eval.IntegerPower") {
    auto parser = fixtures::compile(true);
    auto power = [&](std::string_view source) -> const IR::Module& {
        return pass.translate(ctx, AST::Program(parser.parse(source)), "power");
    };
    auto& mod = power(R"(
        func f() -> Int {
            return eval(2 ** 3 ** 2 + 0 ** 0 + Int(Byte(3) ** Byte(6)));
        }
    )");
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(returned(mod)).value, 512 + 1 + 217);
    try {
        power("func f() -> Int { return eval(2 ** (-1)); }");
        CHECK(false);
    } catch (const std::invalid_argument& error) {
        CHECK(std::string(error.what()).find("negative integer exponent") != std::string::npos);
    }
}

TEST_CASE_FIXTURE(SemanticFile, "Eval.Diagnostics") {
    auto rejects = [&](std::string_view code, std::string_view reason) {
        CHECK(diagnostic(code).find(reason) != std::string::npos);
    };
    rejects("func f() -> Int { return eval(); }", "Expected eval(expression)");
    rejects("func f() -> Int { return eval(1, 2); }", "Expected eval(expression)");
    rejects("func f() -> Int { return eval(x: 1); }", "Expected eval(expression)");
    rejects("func f(x: Int) -> Int { return eval(x); }", "runtime storage");
    rejects("func f() -> Int; const x = f();", "external function");
    rejects("const a = b; const b = a;", "Cyclic constant");
    rejects("const x = 1 / 0;", "division by zero");
    rejects("const x = 1 << 32;", "invalid shift");
    rejects("const x = Byte(300.0);", "out of range");
    rejects("const x: Bool = 1;", "type mismatch");
    rejects("func f() -> Void { let x = 1; { const x = 2; x++; } }", "Not writable");
    rejects("func f() -> Int { return f(); } const n = f();", "call depth limit");
    rejects("func f() -> Int { while (true) {} return 0; } const n = f();", "step limit");
}

TEST_CASE_FIXTURE(SemanticFile, "Heap.AllocationTypes") {
    const auto& object = dynamic_cast<const IR::AllocateExpr&>(returned(translate(
        "func make() -> *Int { return new Int(42); }")));
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(*object.initial).value, 42);
    CHECK(&dynamic_cast<const IR::PointerType&>(object.type).element == &object.element);
    const auto& array = dynamic_cast<const IR::AllocateExpr&>(returned(translate(
        "func make(n: Int) -> [Int;] { return new Int[n]; }")));
    CHECK_EQ(dynamic_cast<const IR::HeapArrayType&>(array.type).rank, 1u);
    CHECK_EQ(array.dimensions.size(), 1u);
}

TEST_CASE_FIXTURE(SemanticFile, "Heap.InvalidOperations") {
    auto rejects = [&](std::string stmt, std::string message) {
        CHECK(diagnostic("func f() -> Void { " + stmt + " }").find(message) != std::string::npos);
    };
    rejects("delete 1;", "requires a pointer");
    rejects("delete[] [1, 2];", "requires a heap array");
    rejects("delete[] new Int();", "requires a heap array");
    rejects("delete new Int[2];", "requires a pointer");
    rejects("let a = new Void();", "allocate Void");
    rejects("let a = new Int[-1];", "Negative array length");
    rejects("let a = new Int[true];", "integer array length");
    rejects("let a = new Int(1, 2);", "one initializer");
    rejects("let a = new Int(true);", "type mismatch");
    rejects("let a = new Int[2, 3]; a[1, 1, 1] = 1;", "rank mismatch");
    rejects("let a = new Int[2]; a[false] = 1;", "integer index");
    rejects("let a = *1;", "Expected pointer");
}

TEST_CASE_FIXTURE(SemanticFile, "Pointers.OffsetsAndAccess") {
    const auto& diff = dynamic_cast<const IR::PointerExpr&>(returned(translate(
        "func diff(p: *Int, q: *const Int) -> Int64 { return q - p; }")));
    CHECK(diff.operation == IR::PointerOp::Difference);
    CHECK_EQ(dynamic_cast<const IR::IntegerType&>(diff.type).bits, 64u);
    const auto& add = dynamic_cast<const IR::PointerExpr&>(returned(translate(
        "func offset(p: *const Int, n: Int) -> *const Int { return n + p; }")));
    CHECK(add.operation == IR::PointerOp::Add);
    CHECK(!dynamic_cast<const IR::PointerType&>(add.type).writable);
    CHECK(add.left.type.kind == IR::TypeKind::Integer);
}

TEST_CASE_FIXTURE(SemanticFile, "Pointers.InvalidOperands") {
    auto rejects = [&](std::string stmt, std::string message) {
        CHECK(diagnostic("func f() -> Void { " + stmt + " }").find(message) != std::string::npos);
    };
    rejects("let p = &(1 + 2);", "addressable");
    rejects("let p = &[1, 2][0];", "temporary");
    rejects("let x: const Int = 0; let p = &x; p[0] = 1;", "Invalid assignment");
    rejects("let x: const Int = 0; let p: *Int = &x;", "Initializer mismatch");
    rejects("let x = 0; delete &x;", "original allocation");
    rejects("let x = 1; let p = &x + &x;", "subtraction");
    rejects("let x = 1; let y = true; let n = &x - &y;", "same element");
    rejects("let x = 1; let p = 2 - &x;", "pointer - integer");
    rejects("let x = 1; let p = &x + 0.5;", "pointer - integer");
    rejects("let x = 1; let p = &x; p += false;", "integer offset");
    rejects("let x = 1; let p = &x; p[0, 1] = 2;", "one index");
    rejects("let p: *Void = null; p++;", "typed pointer");
    rejects("let p: *Void = null; let q = p + 1;", "non-Void");
    rejects("let p: *Int = null; let b = p < null;", "equality");
    rejects("let p: *Int = null; let d = p - null;", "equality");
    CHECK(diagnostic("func bad() -> *Int { let a = [1, 2]; return &a[0] + 1; }")
              .find("local storage") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Annotation.Contracts") {
    auto rejects = [&](std::string code, std::string reason) {
        CHECK(diagnostic(code).find(reason) != std::string::npos);
    };
    const std::string rule = "annotation @a = onEnter(h); ";
    const std::string valid = rule + "func h() -> Void {} ";
    rejects(rule, "handler");
    rejects(rule + "func h(x: Int) -> Void {}", "handler");
    rejects(rule + "func h() -> Int { return 0; }", "handler");
    rejects(rule + "@a func h() -> Void {}", "Annotated handler");
    rejects(valid + "@a @a func f() -> Void {}", "Duplicate annotation");
    rejects(valid + "@a func f() -> Void;", "requires a body");
    rejects(valid + "lifecycle @a = onScopeExit(compose, 0);", "Duplicate annotation");
    rejects("@private @public func f() -> Void {}", "Conflicting visibility");
    rejects("annotation @public = onExit(h);", "Reserved modifier");
    rejects("annotation @a = unknown(h);", "Unknown function event");
}

TEST_CASE_FIXTURE(SemanticFile, "Lifetime.HookContracts") {
    auto rejects = [&](std::string_view code, std::string_view reason) {
        CHECK(diagnostic(code).find(reason) != std::string::npos);
    };
    const std::string release = "lifecycle @finish = onScopeExit(exclusive, 0); ";
    const std::string resource = release + "struct T {} @finish func f(x: T) -> Void {} ";
    rejects("struct T {} @drop func f(x: T) -> Void {}", "Unsupported modifiers");
    rejects(release + "@finish func f(x: Int) -> Void {}", "local record");
    rejects(release + "struct T {} @finish func f(x: T) -> Int { return 0; }", "Void");
    rejects(release + release, "Duplicate lifecycle annotation");
    rejects("lifecycle @private = onScopeExit(exclusive, 0);", "Reserved modifier");
    rejects("lifecycle @x = missing(exclusive, 0);", "Unknown lifecycle event");
    rejects("lifecycle @x = onScopeExit(missing, 0);", "Unknown lifecycle policy");
    rejects(resource + "@finish func g(x: T) -> Void {}", "Exclusive lifecycle conflict");
    rejects(resource + "lifecycle @log = onScopeExit(compose, 1); @log func g(x: T) -> Void {}",
            "Exclusive lifecycle conflict");
    rejects("struct T {} lifecycle @log = onScopeExit(compose, 3); "
            "@log func f(x: T) -> Void {} @log func g(x: T) -> Void {}", "Duplicate lifecycle priority");
    rejects(resource + "func g() -> Void { let t: T; }", "initializer");
    rejects(resource + "func g(t: T) -> T { return t; }", "requires onBindingCopied");
    rejects(resource + "func g() -> Void { let t = T(); let u = t; }", "requires onBindingCopied");
}

TEST_CASE_FIXTURE(SemanticFile, "Lifetime.TransferOnlyOnReturningEdge") {
    auto& mod = translate(R"(
        func choose(flag: Bool) -> Token {
            let a = Token(1);
            let b = Token(2);
            if (flag) { return a; }
            return b;
        }
        struct Token { let n: Int; }
        @drop func dispose(x: Token) -> Void {}
        lifecycle @drop = onScopeExit(exclusive, 0);
    )");
    auto& body = *dynamic_cast<const IR::FunctionDecl&>(*mod.members.front()).body;
    auto& branch = dynamic_cast<const IR::IfStmt&>(*body.statements.at(2));
    auto& yes = dynamic_cast<const IR::BlockStmt&>(branch.thenBranch);
    auto& first = dynamic_cast<const IR::ReturnStmt&>(*yes.statements.front());
    auto& second = dynamic_cast<const IR::ReturnStmt&>(*body.statements.back());
    CHECK_EQ(body.onFallthrough.size(), 2u);
    CHECK_EQ(first.onExit.size(), 1u);
    CHECK_EQ(second.onExit.size(), 1u);
    CHECK_EQ(first.onExit.at(0), body.onFallthrough.at(0));
    CHECK_EQ(second.onExit.at(0), body.onFallthrough.at(1));
}

TEST_CASE_FIXTURE(SemanticFile, "Syntax.TreeAndSource") {
    const auto& kind = returned(translate(
        "func f() -> String { let s = quote { missing() + 1 }; return s.kind; }"));
    CHECK_EQ(dynamic_cast<const IR::StringConstant&>(kind).value, "Elite.BinaryExpr");
    const auto& line = returned(translate(
        "func f() -> Int { let s = quote { missing() +\n 42 }; return s[1].line; }"));
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(line).value, 2);
    const auto& column = returned(translate(
        "func f() -> Int { let s = quote { missing() +\n 42 }; return s[1].column; }"));
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(column).value, 2);
}

TEST_CASE_FIXTURE(SemanticFile, "Syntax.FreshBindingsAndCapturedHoles") {
    const auto& sum = dynamic_cast<const IR::BinaryExpr&>(returned(translate(R"(
        func wrap(e: Syntax) -> Syntax { return quote { let e = 1; $(e) + e }; }
        func f() -> Int { let s = wrap(quote { 20 }); return $(s) + $(s); }
    )")));
    auto local = [&](const IR::ValueExpr& e) {
        const auto& block = dynamic_cast<const IR::BlockExpr&>(e);
        const auto& decl = dynamic_cast<const IR::VariableDeclStmt&>(*block.body.statements.at(0));
        const auto& add = dynamic_cast<const IR::BinaryExpr&>(block.result);
        CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(add.left).value, 20);
        auto& load = dynamic_cast<const IR::LoadExpr&>(add.right);
        CHECK(&dynamic_cast<const IR::LocalRefExpr&>(load.place).variable == &decl.variable);
        return &decl.variable;
    };
    auto first = local(sum.left);
    auto second = local(sum.right);
    CHECK(first != second);
}

TEST_CASE_FIXTURE(SemanticFile, "Syntax.StageDiagnostics") {
    auto rejects = [&](std::string_view code, std::string_view message) {
        auto error = diagnostic(code);
        CHECK(error.find(message) != std::string::npos);
    };
    rejects(R"(func f() -> Int { let s = quote { let a = 1; let a = 2; };
        let item = s.symbol("Elite.VarDecl", "a"); return 0; })", "Ambiguous syntax symbol");
    rejects(R"(func f() -> Int { let s = quote { let a = 1; };
        let item = s.symbol("Elite.VarDecl", "a", 1); return 0; })", "Syntax symbol index out of bounds");
    rejects(R"(func f() -> Int { let s = quote { let a = 1; };
        let item = s.symbol("Elite.FunctionDecl", "a"); return 0; })", "Unknown syntax symbol");
    rejects(R"(func f() -> Int { let s = quote { let a = 1; };
        let n = s.symbolCount("Elite.CallExpr", "a"); return 0; })", "Expected a named syntax kind");
    rejects(R"(func bad(a: Syntax, b: Syntax) -> Syntax { return a; }
        func f() -> Int { let s = quote { 1 }; let t = s.rewrite("Elite.CallExpr", bad); return 0; })",
        "Expected local rewrite rule");
    rejects(R"(func same(a: Syntax) -> Syntax { return a; }
        func f() -> Int { let s = quote { 1 }; let t = s.rewrite("Elite.Missing", same); return 0; })",
        "Expected a registered syntax kind");
    rejects(R"(func replace(a: Syntax) -> Syntax { return quote { 1 }; }
        func f() -> Int { let s = quote { let x = 1; }; let t = s.rewrite("Elite.Identifier", replace); return 0; })",
        "Cross-scope syntax replacement requires an expression field");
    rejects(R"(func f() -> Int { let s = quote { 1 }; return s.fieldSize("left"); })", "unknown field");
    rejects(R"(func f() -> Int { let s = quote { 1 + 2 }; let t = s.withoutChild("left"); return 0; })",
            "wrong cardinality");
    rejects(R"(func f() -> Int { let s = quote { 1 + 2 }; return $(s.child("op")); })", "Incompatible syntax field");
    rejects(R"(func f() -> Int { let s = quote { g(1) }; return $(s.child("arguments", 1)); })", "out of bounds");
    rejects(R"(func f() -> Int { let s = quote { 1 + 2 }; let t = s.withChild("left", quote { 1; }); return 0; })",
            "expression field");
    rejects(R"(func bad(s: Syntax) -> Syntax { if (1) { return s; } return s; }
               func f() -> Int { return @bad(42); })", "Bool condition");
    rejects("func f() -> Int { let s = quote { 1; }; return $(s); }", "statement splice");
    rejects("func f() -> Int { let s = quote { 1 }; return $(s[0]); }", "out of bounds");
    rejects("func f() -> Int { let x = 1; return $(x); }", "runtime storage");
    rejects("func f(x: Int) -> Int { return $(literal(x)); }", "runtime storage");
    rejects("func f() -> Int { const s: Syntax = Int; return 1; }", "Syntax initializer");
    rejects("func g(s: Syntax) -> Syntax { const t: Syntax = s; t = s; return t; } "
            "func f() -> Int { return @g(0); }", "mutable Syntax");
    rejects("func g(s: Syntax) -> Syntax { let t = s; t = Int; return t; } "
            "func f() -> Int { return @g(0); }", "Syntax assignment");
    rejects("func g() -> Syntax { return quote { $(g()) }; } func f() -> Int { return @g(); }",
            "limit");
}

TEST_CASE_FIXTURE(SemanticFile, "Stages.OnlyRequiredArgumentsSpecialize") {
    const auto& mod = translate(R"(
        func offset(x: Int, stride: Int) -> Int { return x * $(literal(stride)); }
        func use(x: Int) -> Int {
            return offset(x, 4) + offset(5, 2 + 2) + offset(x, 3);
        }
    )");
    REQUIRE_EQ(mod.members.size(), 3u);
    auto& sum = dynamic_cast<const IR::BinaryExpr&>(returned(mod));
    auto& pair = dynamic_cast<const IR::BinaryExpr&>(sum.left);
    auto& first = dynamic_cast<const IR::DirectCallExpr&>(pair.left);
    auto& second = dynamic_cast<const IR::DirectCallExpr&>(pair.right);
    auto& third = dynamic_cast<const IR::DirectCallExpr&>(sum.right);
    CHECK(&first.function == &second.function);
    CHECK(&first.function != &third.function);
    CHECK_EQ(first.arguments.size(), 1u);
    CHECK_EQ(first.function.signature.parameters.size(), 1u);
}

TEST_CASE_FIXTURE(SemanticFile, "Stages.RuntimeBoundary") {
    const std::string lift = "func lift(n: Int) -> Int { return $(literal(n)); } ";
    CHECK(diagnostic(lift + "func main(n: Int) -> Int { return lift(n); }")
              .find("runtime storage") != std::string::npos);
    CHECK(diagnostic(lift + "func main() -> Int { let n = 1; return lift(n++); }")
              .find("runtime storage") != std::string::npos);
    CHECK(diagnostic(lift + "func main() -> Int { return lift(1 / 0); }")
              .find("division by zero") != std::string::npos);
    CHECK(diagnostic(lift + "func main() -> Int { let fn = lift; return fn(1) + lift(2); }")
              .find("runtime storage") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Stages.ComptimeFunctionHasNoRuntimeEntity") {
    const auto& mod = translate(R"(
        func main() -> Int { return factorial(5); }
        @comptime func factorial(n: Int) -> Int {
            if (n <= 1) { return 1; }
            return n * factorial(n - 1);
        }
    )");
    REQUIRE_EQ(mod.members.size(), 1u);
    CHECK_EQ(dynamic_cast<const IR::IntegerConstant&>(returned(mod)).value, 120);
}

TEST_CASE_FIXTURE(SemanticFile, "Stages.ExplicitParameterSpecialization") {
    const auto& mod = translate(R"(
        func scale(@comptime stride: Int, x: Int) -> Int { return x * stride; }
        func use(x: Int) -> Int { return scale(4, x) + scale(2 + 2, x); }
    )");
    REQUIRE_EQ(mod.members.size(), 2u);
    auto& sum = dynamic_cast<const IR::BinaryExpr&>(returned(mod));
    auto& first = dynamic_cast<const IR::DirectCallExpr&>(sum.left);
    auto& second = dynamic_cast<const IR::DirectCallExpr&>(sum.right);
    CHECK(&first.function == &second.function);
    CHECK_EQ(first.function.signature.parameters.size(), 1u);
    CHECK_EQ(first.arguments.size(), 1u);
}

TEST_CASE_FIXTURE(SemanticFile, "Stages.ComptimeDiagnostics") {
    const std::string only = "@comptime func f(x: Int) -> Int { return x; } ";
    const std::string param = "func f(@comptime x: Int) -> Int { return 42; } ";
    for (auto& decl : {only, param}) {
        CHECK(diagnostic(decl + "func main(x: Int) -> Int { return f(x); }")
                  .find("runtime storage") != std::string::npos);
        CHECK(diagnostic(decl + "func main() -> Int { let g = f; return g(1); }")
                  .find("direct call") != std::string::npos);
    }
    CHECK(diagnostic("@comptime func f() -> Int;").find("body") != std::string::npos);
    CHECK(diagnostic("func f(@comptime @comptime n: Int) -> Int { return n; }")
              .find("Duplicate") != std::string::npos);
    CHECK(diagnostic("func f(@other x: Int) -> Int { return x; }")
              .find("@other") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.EnumRepresentation") {
    auto& result = returned(translate("enum E: UInt16 { A = 3, B, C = 99 } func f() -> E { return E.B; }"));
    const auto& type = dynamic_cast<const IR::EnumType&>(result.type);
    CHECK_EQ(type.underlying.bits, 16u);
    CHECK(!type.underlying.isSigned);
    CHECK_EQ(type.values.at(1), 4u);
    CHECK(diagnostic("enum E: Float { A }").find("integer") != std::string::npos);
    CHECK(diagnostic("enum E: UInt8 { A = 255, B }").find("out of range") != std::string::npos);
    CHECK(diagnostic("enum E: UInt8 { A = -1 }").find("out of range") != std::string::npos);
    CHECK(diagnostic("enum E: Int8 { A = 128 }").find("out of range") != std::string::npos);
    CHECK(diagnostic("enum E { A = 42, B = 42 }").find("Duplicate enum value") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Semantic.UnionDiagnostics") {
    CHECK(diagnostic("union U { x: Int; x: Float; }").find("Duplicate field") != std::string::npos);
    CHECK(diagnostic("union U { x: U; }").find("Recursive value") != std::string::npos);
    CHECK(diagnostic("union U { x: Fn(Int, Int); }").find("trivial") != std::string::npos);
    CHECK(diagnostic("union U { next: *U; x: Int; }").empty());
}
}

TEST_CASE_FIXTURE(SemanticFile, "C callbacks and variadic argument constraints") {
    CHECK_THROWS(translate("func f(x: Int) -> CFn(Int, Int) { return (y: Int) => x + y; }"));
    CHECK_THROWS(translate("func f(x: Int) -> Int { return x; } func g() -> CFn(Bool, Int) { return f; }"));
    CHECK_THROWS(translate("func f(x: Int, ...) -> Int; func g() -> Int { return f(); }"));
    CHECK_THROWS(translate("func f(x: Int, ...) -> Int; func g(h: Fn(Int)) -> Int { return f(1, h); }"));
}

TEST_CASE_FIXTURE(SemanticFile, "Flow.DefiniteAssignment") {
    auto error = [&](const std::string& body) {
        return diagnostic("func f(flag: Bool) -> Int { let x: Int; " + body + " }");
    };
    for (auto body : {"return x;", "if (flag) { x = 42; } return x;",
                      "while (flag) { x = 42; break; } return x;",
                      "x = x + 1; return x;", "x++; return x;",
                      "flag && x == 1; return 0;",
                      "defer x = x + 1; if (flag) { return 0; } x = 42; return x;"})
        CHECK(error(body).find("uninitialized variable: x") != std::string::npos);
    CHECK(error("if (flag) { return 42; }").find("missing return") != std::string::npos);
    CHECK(error("if (flag) { x = 1; } else { x = 2; } return x;").empty());
    CHECK(error("if (flag) { return 42; } x = 0; return x;").empty());
    CHECK(error("do { x = 42; } while (flag); return x;").empty());
    CHECK(error("defer x = x + 1; x = 42; return x;").empty());
    CHECK(error("return 42; return x;").empty());
    CHECK(error("false && x == 1; return 42;").empty());
}

TEST_CASE_FIXTURE(SemanticFile, "Flow.PartialInitialization") {
    const std::string pair = "struct Pair { let a: Int; let b: Int; } "
                             "func f(flag: Bool) -> Int { let p: Pair; p.a = 1; ";
    CHECK(diagnostic(pair + "return p.a; }").empty());
    CHECK(diagnostic(pair + "return p.b; }").find("uninitialized") != std::string::npos);
    CHECK(diagnostic(pair + "if (flag) { p.b = 1; } let q = p; return q.b; }")
              .find("uninitialized") != std::string::npos);
    CHECK(diagnostic(pair + "p.b = 2; let q = p; return q.a; }").empty());
    const std::string array = "func f(i: Int) -> Int { let a: [Int; 2]; a[0] = 1; ";
    CHECK(diagnostic(array + "return a[0]; }").empty());
    CHECK(diagnostic(array + "return a[1]; }").find("uninitialized") != std::string::npos);
    CHECK(diagnostic(array + "return a[i]; }").find("uninitialized") != std::string::npos);
    CHECK(diagnostic(array + "a[1] = 2; return a[i]; }").empty());
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.AggregateConstantIR") {
    using namespace Elite;
    auto& mod = translate(R"(
        struct Box { let a: [Int; 2]; }
        @comptime func make(n: Int) -> Box {
            let b: Box;
            b.a[0] = n;
            b.a[1] = b.a[0] + 1;
            return b;
        }
        func f() -> Box { return make(41); }
    )");
    auto& box = dynamic_cast<const IR::ConstructExpr&>(returned(mod));
    auto& array = dynamic_cast<const IR::ArrayExpr&>(*box.elements.at(0));
    CHECK(dynamic_cast<const IR::IntegerConstant&>(*array.elements.at(0)).value == 41);
    CHECK(dynamic_cast<const IR::IntegerConstant&>(*array.elements.at(1)).value == 42);
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.ArrayBounds") {
    const std::string code = "func f(i: Int) -> Int { let a: [Int; 2, 2] = [[1,2],[3,4]]; ";
    for (auto body : {"return a[0,i]; } const n = f(2);", "a[i] = 0; return 1; } const n = f(-1);"})
        CHECK(diagnostic(code + body).find("array index out of bounds") != std::string::npos);
    const std::string partial = "func g() -> Int { let a: [Int; 2, 2]; a[1,0] = 42; ";
    CHECK(diagnostic(partial + "return a[2]; }").empty());
    CHECK(diagnostic(partial + "return a[1]; }").find("uninitialized") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.AggregateSpecialization") {
    using namespace Elite;
    auto& mod = translate(R"(
        struct Config { let values: [Int; 2]; }
        func compute(x: Int, @comptime config: Config) -> Int { return x + config.values[1]; }
        func run(x: Int) -> Int {
            return compute(x, Config([1, 20])) + compute(x, Config([1, 10 + 10]));
        }
    )");
    auto& sum = dynamic_cast<const IR::BinaryExpr&>(returned(mod));
    auto& first = dynamic_cast<const IR::DirectCallExpr&>(sum.left);
    auto& second = dynamic_cast<const IR::DirectCallExpr&>(sum.right);
    CHECK(&first.function == &second.function);
    CHECK_EQ(first.arguments.size(), 1u);
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.AggregateBudget") {
    CHECK(diagnostic("func f() -> Int { let a: [Int; 100001]; a[0] = 1; return a[0]; } const n = f();")
              .find("step limit") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.RecordIdentity") {
    using namespace Elite;
    const std::string box =
        "func Box(T: Type) -> Type { struct Data { let value: T; } return Data; } ";
    auto& mod = translate(box + "let A = Box(Int); let B = Box(Int); let C = Box(Bool); "
                                "func f(x: A) -> B { return x; }");
    CHECK_EQ(std::count_if(mod.members.begin(), mod.members.end(), [](auto d) {
        return dynamic_cast<const IR::StructDecl*>(d) != nullptr;
    }), 2);
    CHECK(diagnostic(box + "func Other(T: Type) -> Type { struct Data { let value: T; } return Data; } "
                           "func f() -> Box(Int) { return Other(Int)(42); }")
              .find("Return type mismatch") != std::string::npos);
    CHECK(!diagnostic(box + "let B = Box(Int); func f(x: Data) -> Int { return x.value; }").empty());
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.RecordDiagnostics") {
    auto error = [&](std::string fields) {
        return diagnostic("func Box(T: Type) -> Type { struct Data { " + fields +
                          " } return Data; } let B = Box(Int);");
    };
    CHECK(error("let x: T; let x: Int;").find("Duplicate field") != std::string::npos);
    CHECK(error("let x: Void;").find("Void field") != std::string::npos);
    CHECK(error("let x = 1;").find("explicitly typed field") != std::string::npos);
    CHECK(!diagnostic("func Buf(n: Int) -> Type { struct R { let a: [Int; n]; } return R; } "
                           "let B = Buf(-1);").empty());
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.MetadataFlow") {
    auto error = [&](std::string body) {
        return diagnostic("struct P { let a: Int; } func F(T: Type) -> Type { " +
                          body + " } let Result = F(P);");
    };
    CHECK(error("if (true) { return Int; } return fields(T)[9].type;").empty());
    CHECK(error("let i = 1; return fields(T)[i].type;").find("out of bounds") != std::string::npos);
    CHECK(error("let i = 1; if (i) { return T; } return Int;").find("Bool") != std::string::npos);
    CHECK(error("break; return T;").find("outside loop") != std::string::npos);
    CHECK(error("while (true) {} return T;").find("step limit") != std::string::npos);
    CHECK(error("const R: Type = T; R = Bool; return R;").find("mutable") != std::string::npos);
    CHECK(!error("for (let i = 0; i < 1; i++) {} return fields(T)[i].type;").empty());
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.MetadataValues") {
    auto error = [&](std::string source) {
        return diagnostic("struct Info { let t: Type; let n: Int; } " + source);
    };
    CHECK(error("const p = Info(Int, 1); func f() -> Int { return p.n; }").empty());
    CHECK(!error("let p = Info(1, 2);").empty());
    CHECK(!error("let a: [Type; 2] = [Int];").empty());
    CHECK(!error("let a: [Type; 2] = [Int, quote { 1 }];").empty());
    CHECK(!error("let a: [Type; 1] = [Int]; let t = a[1];").empty());
    CHECK(!error("func f(n: Int) -> Int { let p = Info(Int, n); return p.n; }").empty());
    CHECK(!error("func f() -> Int { let p = Info(Int, 1); return p; }").empty());
    CHECK(!error("struct Other { let t: Type; let n: Int; } "
                 "func f(p: Info) -> Type { return p.t; } let T = f(Other(Int, 1));").empty());
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.MixedAggregateBounds") {
    auto check = [&](std::string index) {
        return diagnostic("struct Grid { let t: Type; let a: [Int; 2, 2]; } "
                          "func edit(p: Grid) -> Grid { let q = p; q.a[" + index +
                          "] = 42; return q; } let value = edit(Grid(Int, [[0,1],[2,3]]));");
    };
    CHECK(check("1, 0").empty());
    CHECK(check("0, 2").find("out of bounds") != std::string::npos);
    CHECK(check("-1").find("out of bounds") != std::string::npos);
    CHECK(check("0, 0, 0").find("rank mismatch") != std::string::npos);
}

TEST_CASE_FIXTURE(SemanticFile, "Comptime.CallBindings") {
    auto error = [&](std::string args) {
        return diagnostic("func pick(T: Type, n: Int, a: [Type; n], i: Int = n - 1) -> Type { "
                          "return a[i]; } let R = pick(" + args + ");");
    };
    CHECK(error("Int, 2, [Bool, Int]").empty());
    CHECK(error("Int, 2, [Bool]").find("Invalid compile-time argument") != std::string::npos);
    CHECK(error("Int, 2").find("Missing argument") != std::string::npos);
    CHECK(error("Int, T: Bool").find("Duplicate argument") != std::string::npos);
    CHECK(error("other: Int").find("Unknown parameter") != std::string::npos);
    CHECK(error("T: Int, 2").find("Positional argument") != std::string::npos);
    CHECK(!diagnostic("func change(T: Type) -> Type { T = Bool; return T; } let R = change(Int);").empty());
    CHECK(!diagnostic("func bad(T: Type, x: T) -> Type { return T; } let R = bad(Int, true);").empty());
    CHECK(diagnostic("func F(T: Type) -> Type { return F(T); } let R = F(Int);")
              .find("call depth limit") != std::string::npos);
}
