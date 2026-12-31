#include "AST/EliteNodes.h"
#include <gtest/gtest.h>

namespace {
using namespace Elite::AST;

TEST(EliteNodes, TransformFunction) {
    Registry r;
    registerEliteNodes(r);
    Identifier x(r, "x");
    NamedType number(r, "Int");
    Parameter p(r, x, number, {});
    BinaryExpr sum(r, "+", x, IntLiteral(r, 1));
    ReturnStmt ret(r, sum);
    Block body(r, {ret});
    FunctionDecl fn(r, Identifier(r, "inc"), number, {p}, body, {});
    Module module(r, {fn});
    auto parsed = module.declarations().at(0).as<FunctionDecl>();
    EXPECT_EQ(parsed.parameters().at(0).name().name(), "x");
    auto stmt = parsed.body().value().statements().at(0).as<ReturnStmt>();
    auto expr = stmt.value().value().as<BinaryExpr>();
    auto changed = expr.withRight(r, IntLiteral(r, 2));
    auto updated = fn.withBody(r, Block(r, {stmt.withValue(r, changed)}));
    EXPECT_EQ(changed.left().node(), x.node());
    EXPECT_EQ(expr.right().as<IntLiteral>().value(), 1);
    EXPECT_EQ(updated.body().value().statements()[0].as<ReturnStmt>()
                  .value().value().as<BinaryExpr>().right().as<IntLiteral>().value(), 2);
    EXPECT_FALSE(fn.withBody(r, {}).body());
    EXPECT_THROW(expr.as<CallExpr>(), std::invalid_argument);
    EXPECT_THROW(Expr(body.node()), std::invalid_argument);
}

TEST(EliteNodes, ForeignExpressionAndSplicing) {
    Registry r;
    registerEliteNodes(r);
    r.define({"SQL.Param", {"Elite.Expr"}, {{"input", Type::Child, "Elite.Expr"}}});
    Identifier x(r, "age");
    Expr sql(r.make("SQL.Param", {{Value(x.node())}}));
    CallExpr call(r, Identifier(r, "run"), {sql});
    EXPECT_EQ(call.arguments()[0].node(), sql.node());
    QuoteExpr fragment(r, ListNode(r, {SpliceExpr(r, call), NamedType(r, "Int")}));
    EXPECT_TRUE(fragment.fragment().as<ListNode>().items()[0].is<SpliceExpr>());
    EXPECT_THROW(IndexExpr(r, x, {}), std::invalid_argument);
    EXPECT_THROW(r.replace(*call.node(), "callee", {Value(Block(r, {}).node())}),
                 std::invalid_argument);
}
}
