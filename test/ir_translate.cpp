#include "IR/ControlFlow.h"
#include "Translater/Optimize.h"
#include "IR/Schema.h"
#include "Translater/IRTranslate.h"
#include "AstTestSupport.h"
#include <zeroerr.h>

namespace {
namespace A = Elite::AST;
namespace I = Elite::IR;
using namespace Elite::Translater;

struct IRTranslateTest {
    A::Registry r;
    I::IRContext ctx;
    IRTranslate pass;
    IRTranslateTest() { A::registerEliteNodes(r); }
    A::Identifier id(const char* name) { return A::Identifier(r, name); }
    A::IntLiteral number(int n) { return A::IntLiteral(r, n); }
};

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.InstanceLifecycle") {
    using namespace Elite::TypeSystem;
    I::TypeContext types(ctx);
    auto decl = id("Box");
    InstanceKey key(decl.node(), {&types.integer(32)});
    InstanceCache<int> instances;
    {
        auto pending = instances.begin(key, 1, "Box");
        REQUIRE(instances.find(key));
        CHECK_EQ(*instances.find(key), 1);
        // Abandoned expansions leave no partial entry.
    }
    CHECK(instances.find(key) == nullptr);
    {
        auto pending = instances.begin(key, 2, "Box");
        pending.publish(3);
        CHECK_EQ(instances.size(), 1u);
        CHECK_EQ(*instances.find(key), 3);
    }
    // A named recursive declaration sees its own shell only in its body.
    {
        auto named = instances.begin(key, 4, "NamedBox");
        CHECK_EQ(*instances.find(key), 4);
    }
    CHECK_EQ(*instances.find(key), 3);
    CHECK(instances.find(InstanceKey(id("Box").node(), {&types.integer(32)})) == nullptr);
    CHECK(instances.find(InstanceKey(decl.node(), {&types.integer(32, false)})) == nullptr);
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.NamespaceIdentity") {
    A::NamedType type(r, "Int");
    A::Block body(r, {A::ReturnStmt(r, number(42))});
    A::FunctionDecl answer(r, id("answer"), type, {}, body, {id("internal")});
    A::NamespaceDecl inner(r, id("inner"), A::Block(r, {answer}));
    A::NamespaceDecl outer(r, id("outer"), A::Block(r, {inner}));
    const auto& unit = pass.translate(ctx, A::Module(r, {outer}), "pkg/example.e");
    const auto& symbol = unit.members.at(0)->symbol;
    CHECK_EQ(symbol.owner, &unit.symbol);
    CHECK_EQ(symbol.lexical.visibility, I::Visibility::Internal);
    REQUIRE(symbol.lexical.space != nullptr);
    CHECK_EQ(symbol.lexical.space->name, "inner");
    REQUIRE(symbol.lexical.space->lexical.space != nullptr);
    CHECK_EQ(symbol.lexical.space->lexical.space->name, "outer");
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.PrescanAndExpandOnce") {
    A::NamedType type(r, "Int");
    A::CallExpr next(r, id("next"), {});
    A::MacroCall square(r, id("square"), {next}, {});
    A::Block body(r, {A::ReturnStmt(r, square)});
    A::FunctionDecl main(r, id("main"), type, {}, body, {});
    A::FunctionDecl external(r, id("next"), type, {}, {}, {});

    A::VarDecl temp(r, id("t"), {}, A::SpliceExpr(r, id("x")));
    A::BinaryExpr product(r, "*", id("t"), id("t"));
    A::BlockExpr result(r, A::Block(r, {temp}), product);
    A::MacroDecl macro(r, id("square"), {id("x")},
                       A::Block(r, {A::ReturnStmt(r, A::QuoteExpr(r, result))}));
    const auto& module = pass.translate(ctx, A::Module(r, {main, macro, external}), "example");
    REQUIRE_EQ(module.members.size(), 2u);
    const auto& fn = dynamic_cast<const I::FunctionDecl&>(*module.members[0]);
    const auto& callee = dynamic_cast<const I::FunctionDecl&>(*module.members[1]);
    REQUIRE(fn.body != nullptr);
    const auto& ret = dynamic_cast<const I::ReturnStmt&>(*fn.body->statements.at(0));
    const auto& block = dynamic_cast<const I::BlockExpr&>(*ret.result);
    REQUIRE_EQ(block.body.statements.size(), 1u);
    const auto& decl = dynamic_cast<const I::VariableDeclStmt&>(*block.body.statements[0]);
    CHECK_EQ(decl.variable.owner, &fn.function);
    const auto& call = dynamic_cast<const I::DirectCallExpr&>(*decl.initializer);
    CHECK_EQ(&call.function, &callee.function);
    const auto& mul = dynamic_cast<const I::BinaryExpr&>(block.result);
    CHECK_EQ(mul.operation, I::BinaryOp::Multiply);
    for (auto v : {&mul.left, &mul.right}) {
        const auto& load = dynamic_cast<const I::LoadExpr&>(*v);
        CHECK_EQ(&dynamic_cast<const I::LocalRefExpr&>(load.place).variable, &decl.variable);
    }
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.SpliceUsesCallersScope") {
    A::VarDecl outer(r, id("t"), {}, number(1));
    A::VarDecl inner(r, id("t"), {}, number(2));
    A::MacroDecl macro(r, id("m"), {id("x")}, A::Block(r, {inner, A::ReturnStmt(r, id("x"))}));
    A::MacroCall call(r, id("m"), {id("t")}, {});
    const auto& code = pass.translate(ctx, A::Program(r, {outer, A::ExprStmt(r, call), macro}));
    const auto& decl = dynamic_cast<const I::VariableDeclStmt&>(*code.statements.at(0));
    const auto& stmt = dynamic_cast<const I::ExprStmt&>(*code.statements.at(1));
    const auto& block = dynamic_cast<const I::BlockExpr&>(stmt.expression);
    const auto& read = dynamic_cast<const I::LoadExpr&>(block.result);
    CHECK_EQ(&dynamic_cast<const I::LocalRefExpr&>(read.place).variable, &decl.variable);
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, call); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.RegisteredRulesReceiveUnevaluatedSyntax") {
    pass.onMacro("first", [](Translation& t, A::MacroCall call) -> const I::ValueExpr& {
        return t.expression(call.arguments().at(0));
    });
    r.define({"SQL.Param", {"Elite.Expr"}, {{"input", A::Type::Child, "Elite.Expr"}}});
    A::Expr param(r.make("SQL.Param", {{A::Value(number(18).node())}}));
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, param); }));
    pass.onExpr("SQL.Param", [](Translation& t, A::Expr expr) -> const I::ValueExpr& {
        return t.expression(A::Expr(expr.node()->one("input").asChild()));
    });
    A::MacroCall call(r, id("first"), {param, id("unbound")}, {});
    CHECK_EQ(dynamic_cast<const I::IntegerConstant&>(pass.translate(ctx, call)).value, 18);
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.RejectsInvalidPrograms") {
    A::MacroCall call(r, id("again"), {}, {});
    A::MacroDecl recursive(r, id("again"), {}, A::Block(r, {A::ExprStmt(r, call)}));
    A::Program program(r, {recursive, A::ExprStmt(r, call)});
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, program); }));
    A::MacroDecl needsArg(r, id("again"), {id("x")}, A::Block(r, {A::ExprStmt(r, id("x"))}));
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {needsArg, A::ExprStmt(r, call)})); }));
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {A::BreakStmt(r)})); }));
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::BinaryExpr(r, "+", number(1), A::BoolLiteral(r, 1))); }));
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, id("unknown")); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.LoopTargetAndAssignment") {
    A::VarDecl var(r, id("i"), {}, number(0));
    A::BinaryExpr cond(r, "<", id("i"), number(10));
    A::AssignExpr step(r, "=", id("i"), A::BinaryExpr(r, "+", id("i"), number(1)));
    A::ForStmt loop(r, var, cond, step, A::ContinueStmt(r));
    const auto& code = pass.translate(ctx, A::Program(r, {loop}));
    const auto& lowered = dynamic_cast<const I::ForStmt&>(*code.statements.at(0));
    CHECK_EQ(&dynamic_cast<const I::ContinueStmt&>(lowered.body).target, &lowered.label);
    CHECK_EQ(dynamic_cast<const I::AssignExpr&>(lowered.step).type.kind, I::TypeKind::Integer);
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.NestedMacrosPreserveParameterIdentity") {
    A::NamedType type(r, "Int");
    A::Parameter p(r, {}, id("x"), type, {});
    A::MacroDecl negate(r, id("neg"), {id("x")},
                        A::Block(r, {A::ExprStmt(r, A::UnaryExpr(r, "-", id("x")))}));
    A::MacroCall inner(r, id("neg"), {id("x")}, {});
    A::MacroCall outer(r, id("neg"), {inner}, {});
    A::FunctionDecl fn(r, id("f"), type, {p}, A::Block(r, {A::ReturnStmt(r, outer)}), {});
    const auto& module = pass.translate(ctx, A::Module(r, {negate, fn}), "example");
    const auto& decl = dynamic_cast<const I::FunctionDecl&>(*module.members.at(0));
    const auto& ret = dynamic_cast<const I::ReturnStmt&>(*decl.body->statements.at(0));
    const auto& first = dynamic_cast<const I::UnaryExpr&>(*ret.result);
    const auto& second = dynamic_cast<const I::UnaryExpr&>(first.operand);
    const auto& read = dynamic_cast<const I::LoadExpr&>(second.operand);
    CHECK_EQ(&dynamic_cast<const I::ParameterRefExpr&>(read.place).variable, decl.parameters.at(0));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.SourceMacroDiscardsUnusedArgument") {
    A::MacroDecl first(r, id("first"), {id("a"), id("b")},
                       A::Block(r, {A::ReturnStmt(r, id("a"))}));
    A::MacroCall call(r, id("first"), {number(7), id("unbound")}, {});
    const auto& code = pass.translate(ctx, A::Program(r, {first, A::ExprStmt(r, call)}));
    const auto& stmt = dynamic_cast<const I::ExprStmt&>(*code.statements.at(0));
    CHECK_EQ(dynamic_cast<const I::IntegerConstant&>(stmt.expression).value, 7);
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.MacroCanWriteToCallerPlace") {
    A::VarDecl local(r, id("x"), {}, number(1));
    A::AssignExpr assign(r, "=", id("dst"), number(42));
    A::MacroDecl set(r, id("set"), {id("dst")}, A::Block(r, {A::ExprStmt(r, assign)}));
    A::MacroCall call(r, id("set"), {id("x")}, {});
    const auto& code = pass.translate(ctx, A::Program(r, {local, set, A::ExprStmt(r, call)}));
    const auto& decl = dynamic_cast<const I::VariableDeclStmt&>(*code.statements.at(0));
    const auto& stmt = dynamic_cast<const I::ExprStmt&>(*code.statements.at(1));
    const auto& write = dynamic_cast<const I::AssignExpr&>(stmt.expression);
    CHECK_EQ(&dynamic_cast<const I::LocalRefExpr&>(write.target).variable, &decl.variable);
    CHECK_EQ(dynamic_cast<const I::IntegerConstant&>(write.value).value, 42);
    A::MacroCall bad(r, id("set"), {number(1)}, {});
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {set, A::ExprStmt(r, bad)})); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.MacroFreeNameCannotCaptureCallerLocal") {
    A::VarDecl local(r, id("hidden"), {}, number(1));
    A::MacroDecl macro(r, id("m"), {}, A::Block(r, {A::ReturnStmt(r, id("hidden"))}));
    A::MacroCall call(r, id("m"), {}, {});
    A::Program program(r, {local, macro, A::ExprStmt(r, call)});
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, program); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.MutualRecursionIsBoundedAndNextRunIsClean") {
    A::ExprStmt a(r, A::MacroCall(r, id("a"), {}, {}));
    A::ExprStmt b(r, A::MacroCall(r, id("b"), {}, {}));
    A::MacroDecl first(r, id("a"), {}, A::Block(r, {b}));
    A::MacroDecl second(r, id("b"), {}, A::Block(r, {a}));
    try {
        pass.translate(ctx, A::Program(r, {first, second, a}));
        REQUIRE(false);
    } catch (const std::invalid_argument& error) {
        CHECK_NE(std::string(error.what()).find("Macro expansion limit"), std::string::npos);
    }
    A::MacroDecl replacement(r, id("a"), {}, A::Block(r, {A::ReturnStmt(r, number(3))}));
    CHECK_EQ(pass.translate(ctx, A::Program(r, {replacement, a})).statements.size(), 1u);
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, b.expression()); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.RejectsDuplicateMacroAndParameterNamesDuringPrescan") {
    A::Block body(r, {A::ReturnStmt(r, number(0))});
    A::MacroDecl macro(r, id("m"), {}, body);
    A::MacroDecl duplicate(r, id("m"), {id("x"), id("x")}, body);
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {macro, macro})); }));
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {duplicate})); }));
    pass.onMacro("m", [](Translation& t, A::MacroCall) -> const I::ValueExpr& {
        return t.builder.integer(t.builder.types.integer(32), 1);
    });
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {macro})); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.ShadowingInitializerAndScopeExitResolveToOuterSymbol") {
    A::VarDecl outer(r, id("x"), {}, number(9));
    A::VarDecl inner(r, id("x"), {}, id("x"));
    A::ExprStmt read(r, id("x"));
    A::Block nested(r, {inner, read});
    const auto& code = pass.translate(ctx, A::Program(r, {outer, nested, read}));
    const auto& x = dynamic_cast<const I::VariableDeclStmt&>(*code.statements.at(0));
    const auto& block = dynamic_cast<const I::BlockStmt&>(*code.statements.at(1));
    const auto& y = dynamic_cast<const I::VariableDeclStmt&>(*block.statements.at(0));
    auto symbol = [](const I::Expr& e) {
        const auto& load = dynamic_cast<const I::LoadExpr&>(e);
        return &dynamic_cast<const I::LocalRefExpr&>(load.place).variable;
    };
    CHECK_NE(&x.variable, &y.variable);
    CHECK_EQ(symbol(*y.initializer), &x.variable);
    CHECK_EQ(symbol(dynamic_cast<const I::ExprStmt&>(*block.statements.at(1)).expression),
              &y.variable);
    CHECK_EQ(symbol(dynamic_cast<const I::ExprStmt&>(*code.statements.at(2)).expression),
              &x.variable);
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {outer, inner})); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.NestedLoopJumpsUseNearestLabel") {
    A::BoolLiteral yes(r, 1);
    A::WhileStmt inner(r, yes, A::BreakStmt(r));
    A::WhileStmt outer(r, yes, A::Block(r, {inner, A::ContinueStmt(r)}));
    const auto& code = pass.translate(ctx, A::Program(r, {outer}));
    const auto& loop = dynamic_cast<const I::WhileStmt&>(*code.statements.at(0));
    const auto& body = dynamic_cast<const I::BlockStmt&>(loop.body);
    const auto& nested = dynamic_cast<const I::WhileStmt&>(*body.statements.at(0));
    CHECK_NE(&nested.label, &loop.label);
    CHECK_EQ(&dynamic_cast<const I::BreakStmt&>(nested.body).target, &nested.label);
    CHECK_EQ(&dynamic_cast<const I::ContinueStmt&>(*body.statements.at(1)).target, &loop.label);
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.BranchLocalsStayInBranchAndConditionsRequireBool") {
    A::VarDecl local(r, id("x"), {}, number(1));
    A::IfStmt branch(r, A::BoolLiteral(r, 1), local, local);
    const auto& code = pass.translate(ctx, A::Program(r, {branch}));
    const auto& stmt = dynamic_cast<const I::IfStmt&>(*code.statements.at(0));
    REQUIRE(stmt.elseBranch != nullptr);
    CHECK_NE(&dynamic_cast<const I::VariableDeclStmt&>(stmt.thenBranch).variable,
              &dynamic_cast<const I::VariableDeclStmt&>(*stmt.elseBranch).variable);
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {branch, A::ExprStmt(r, id("x"))})); }));
    A::IfStmt bad(r, number(1), local, {});
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {bad})); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.ShortCircuitOperatorsKeepSeparateOperands") {
    A::BinaryExpr cmp(r, "<=", number(1), number(2));
    A::UnaryExpr neg(r, "!", A::BoolLiteral(r, 0));
    const auto& e = pass.translate(ctx, A::BinaryExpr(r, "&&", cmp, neg));
    const auto& op = dynamic_cast<const I::LogicalExpr&>(e);
    CHECK_EQ(op.operation, I::LogicalOp::And);
    CHECK_EQ(op.type.kind, I::TypeKind::Bool);
    CHECK_EQ(dynamic_cast<const I::CompareExpr&>(op.left).operation, I::CompareOp::LessEqual);
    CHECK_EQ(dynamic_cast<const I::UnaryExpr&>(op.right).operation, I::UnaryOp::Not);
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::BinaryExpr(r, "||", cmp, number(1))); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.ExplicitConversionResolvesWideFunctionArgument") {
    A::NamedType wide(r, "Int64");
    A::Parameter param(r, {}, id("n"), wide, {});
    A::FunctionDecl target(r, id("f"), wide, {param}, {}, {});
    auto translate = [&](std::vector<A::Expr> args) -> const I::Module& {
        A::CallExpr call(r, id("f"), args);
        A::Block body(r, {A::ReturnStmt(r, call)});
        A::FunctionDecl main(r, id("main"), wide, {}, body, {});
        return pass.translate(ctx, A::Module(r, {main, target}), "test");
    };
    CHECK(throwsInvalidArgument([&] { (void)translate({}); }));
    // Literals take the parameter type. Already typed expressions still need a cast.
    CHECK_EQ(translate({number(1)}).members.size(), 2u);
    CHECK(throwsInvalidArgument([&] { (void)translate({A::BinaryExpr(r, "+", number(1), number(2))}); }));
    const auto& module = translate({A::CastExpr(r, wide, number(1))});
    const auto& main = dynamic_cast<const I::FunctionDecl&>(*module.members.at(0));
    const auto& ret = dynamic_cast<const I::ReturnStmt&>(*main.body->statements.at(0));
    const auto& call = dynamic_cast<const I::DirectCallExpr&>(*ret.result);
    const auto& cast = dynamic_cast<const I::ConversionExpr&>(*call.arguments.at(0));
    CHECK_EQ(&cast.type, call.signature.parameters.at(0));
    CHECK_EQ(dynamic_cast<const I::IntegerType&>(cast.type).bits, 64u);
    CHECK_EQ(dynamic_cast<const I::IntegerType&>(cast.operand.type).bits, 32u);
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.ChecksReturnTypeAndFunctionBoundary") {
    auto translate = [&](const char* type, A::ReturnStmt ret) -> const I::Module& {
        A::FunctionDecl fn(r, id("f"), A::NamedType(r, type), {}, A::Block(r, {ret}), {});
        return pass.translate(ctx, A::Module(r, {fn}), "test");
    };
    A::ReturnStmt empty(r, {});
    A::ReturnStmt value(r, number(1));
    CHECK_EQ(translate("Void", empty).members.size(), 1u);
    CHECK(throwsInvalidArgument([&] { (void)translate("Int", empty); }));
    CHECK(throwsInvalidArgument([&] { (void)translate("Void", value); }));
    CHECK(throwsInvalidArgument([&] { (void)translate("Bool", value); }));
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {empty})); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "IRTranslateTest.RejectsCallbackResultsOwnedByOtherContext") {
    I::IRContext other;
    I::IRBuilder builder(other);
    const auto& foreign = builder.integer(builder.types.integer(32), 5);
    pass.onExpr(A::IntLiteral::kindName(), [&](Translation&, A::Expr) -> const I::ValueExpr& {
        return foreign;
    });
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, number(1)); }));
    pass.onStmt(A::BreakStmt::kindName(), [&](Translation&, A::Stmt) -> const I::Stmt& {
        return other.create<I::ExprStmt>({}, foreign);
    });
    CHECK(throwsInvalidArgument([&] { (void)pass.translate(ctx, A::Program(r, {A::BreakStmt(r)})); }));
}
}

namespace {
struct LiteralSum {
    static inline int runs;
    int operator()(const I::Module& module) const {
        ++runs;
        int sum = 0;
        I::walk(module, [&](const I::IRNode& node) {
            if (I::kindOf(node) == I::NodeKind::IntegerConstant)
                sum += static_cast<const I::IntegerConstant&>(node).value;
        });
        return sum;
    }
};

struct ReplaceSeven {
    I::IRBuilder& builder;
    const I::IRNode& operator()(const I::IRNode& node) const { return node; }
    const I::IRNode& operator()(const I::IntegerConstant& value) const {
        if (value.value == 7) return builder.integer(builder.types.integer(32), 42);
        return value;
    }
};

TEST_CASE_FIXTURE(IRTranslateTest, "PassManager.PipelineOrderAndAnalysisLifetime") {
    LiteralSum::runs = 0;
    std::vector<int> results;
    auto observe = [&](ModuleAnalyses& a) { results.push_back(a.get<LiteralSum>()); };
    pass.passes.addCheck("before", observe);
    pass.passes.add("noop", [](I::IRContext&, ModuleAnalyses& a) -> const I::Module& { return a.module(); });
    pass.passes.addCheck("cached", observe);
    pass.passes.add("replace", [](I::IRContext& arena, ModuleAnalyses& a) -> const I::Module& {
        I::IRBuilder b(arena);
        return dynamic_cast<const I::Module&>(I::rewriteTyped(arena, a.module(), ReplaceSeven{b}));
    });
    pass.passes.addCheck("after", observe);
    auto program = A::Program(r, {A::ReturnStmt(r, number(7))});
    const auto& module = pass.translateMain(ctx, program);
    std::vector<int> expected{7, 7, 42};
    CHECK(results == expected);
    CHECK_EQ(LiteralSum::runs, 2);
    CHECK(I::print(module).find("42") != std::string::npos);
    pass.passes.addCheck("only", observe, "inspect");
    CHECK_EQ(&pass.passes.run(ctx, module, "inspect"), &module);
    CHECK_EQ(LiteralSum::runs, 3);
    CHECK(throwsInvalidArgument([&] { pass.passes.addCheck("only", observe, "inspect"); }));
    CHECK(throwsInvalidArgument([&] { pass.passes.run(ctx, module, "unknown"); }));
}

TEST_CASE_FIXTURE(IRTranslateTest, "PassManager.RejectsInvalidOutputBeforeNextStage") {
    const auto& module = pass.translateMain(ctx, A::Program(r, {}));
    bool reached = false;
    pass.passes.add("broken", [](I::IRContext& arena, ModuleAnalyses& a) -> const I::Module& {
        auto& m = a.module();
        auto& owner = static_cast<const I::ModuleSymbol&>(m.symbol);
        auto f = m.members.front();
        return arena.create<I::Module>({}, owner, I::Declarations{f, f});
    });
    pass.passes.addCheck("unreachable", [&](ModuleAnalyses&) { reached = true; });
    std::string diagnostic;
    try { pass.passes.run(ctx, module); }
    catch (const std::invalid_argument& e) { diagnostic = e.what(); }
    CHECK(diagnostic.find("module/broken") != std::string::npos);
    CHECK(diagnostic.find("duplicate declaration") != std::string::npos);
    CHECK(!reached);
}
}

namespace {
TEST_CASE_FIXTURE(IRTranslateTest, "PassManager.PrunesOnlyDeadOccurrencesAndPreservesCleanup") {
    I::IRBuilder b(ctx);
    const auto& i = b.types.integer(32);
    const auto& m = ctx.create<I::ModuleSymbol>({}, "test");
    const auto& f = ctx.create<I::FunctionSymbol>({}, "f", b.types.function({}, i), &m);
    const auto& label = ctx.create<I::LabelSymbol>({}, "exit", &f);
    const auto& effect = ctx.create<I::ExprStmt>({}, b.integer(i, 9));
    const auto& cleanup = ctx.create<I::CleanupStmt>({}, label, effect);
    const auto& ret = ctx.create<I::ReturnStmt>({}, f, &b.integer(i, 42), I::Cleanups{&cleanup});
    const auto& cond = ctx.create<I::BoolConstant>({}, b.types.primitive(I::TypeKind::Bool), true);
    const auto& branch = ctx.create<I::IfStmt>({}, cond, ret, &ret);
    const auto& body = ctx.create<I::BlockStmt>({}, I::Statements{&effect, &branch, &effect}, I::Cleanups{&cleanup});
    const auto& fn = ctx.create<I::FunctionDecl>({}, f, I::Parameters{}, &body);
    const auto& module = ctx.create<I::Module>({}, m, I::Declarations{&fn});
    pass.passes.add("prune", pruneUnreachable);
    const auto& result = pass.passes.run(ctx, module);
    auto out = dynamic_cast<const I::FunctionDecl&>(*result.members.front()).body;
    CHECK_EQ(out->statements.size(), 2u);
    CHECK_EQ(out->statements.front(), &effect);
    CHECK_EQ(out->statements.back(), &branch);
    CHECK(out->onFallthrough.empty());
    CHECK_EQ(ret.onExit.front(), &cleanup);
    CHECK_EQ(&pass.passes.run(ctx, result), &result);
}

TEST_CASE_FIXTURE(IRTranslateTest, "ControlFlow.ContinueThroughStepAndBreakThroughExit") {
    I::IRBuilder b(ctx);
    const auto& label = ctx.create<I::LabelSymbol>({}, "loop");
    const auto& cond = ctx.create<I::BoolConstant>({}, b.types.primitive(I::TypeKind::Bool), true);
    const auto& step = b.integer(b.types.integer(32), 1);
    const auto& init = ctx.create<I::BlockStmt>({}, I::Statements{});
    const auto& again = ctx.create<I::ContinueStmt>({}, label);
    const auto& stop = ctx.create<I::BreakStmt>({}, label);
    const auto& branch = ctx.create<I::IfStmt>({}, cond, again, &stop);
    const auto& loop = ctx.create<I::ForStmt>({}, label, init, cond, step, branch);
    const auto& block = ctx.create<I::BlockStmt>({}, I::Statements{&loop});
    I::ControlFlow graph(block);
    auto reached = graph.reachable();
    size_t checked = 0;
    for (size_t i = 0; i < graph.vertices.size(); ++i) {
        auto& v = graph.vertices[i];
        CHECK(reached[i]);
        if (v.node == &again || v.node == &stop || v.node == &step) {
            ++checked;
            auto target = graph.vertices.at(v.successors.at(0)).node;
            if (v.node == &again) CHECK_EQ(target, &step);
            if (v.node == &stop) CHECK(target == nullptr);
            if (v.node == &step) CHECK_EQ(target, &loop);
        }
    }
    CHECK_EQ(checked, 3u);
}
}
