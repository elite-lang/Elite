#include "AST/EliteNodes.h"
#include "AstTestSupport.h"
#include <zeroerr.h>

namespace {
using namespace Elite::AST;

TEST_CASE("EliteNodes.TransformFunction") {
    Registry r;
    registerEliteNodes(r);
    CHECK(r.kindCount() > 0);
    CHECK_EQ(r.kindAt(0), "Elite.Identifier");
    CHECK(r.contains("Elite.FunctionDecl"));
    Identifier x(r, "x");
    NamedType number(r, "Int");
    Parameter p(r, {}, x, number, {});
    BinaryExpr sum(r, "+", x, IntLiteral(r, 1));
    ReturnStmt ret(r, sum);
    Block body(r, {ret});
    FunctionDecl fn(r, Identifier(r, "inc"), number, {p}, body, {});
    Module module(r, {fn});
    auto parsed = module.declarations().at(0).as<FunctionDecl>();
    CHECK_EQ(parsed.parameters().at(0).name().name(), "x");
    auto stmt = parsed.body().value().statements().at(0).as<ReturnStmt>();
    auto expr = stmt.value().value().as<BinaryExpr>();
    auto changed = expr.withRight(r, IntLiteral(r, 2));
    auto updated = fn.withBody(r, Block(r, {stmt.withValue(r, changed)}));
    CHECK_EQ(changed.left().node(), x.node());
    CHECK_EQ(expr.right().as<IntLiteral>().value(), 1);
    CHECK_EQ(updated.body().value().statements()[0].as<ReturnStmt>()
                  .value().value().as<BinaryExpr>().right().as<IntLiteral>().value(), 2);
    CHECK(!fn.withBody(r, {}).body());
    CHECK(throwsInvalidArgument([&] { (void)expr.as<CallExpr>(); }));
    CHECK(throwsInvalidArgument([&] { (void)Expr(body.node()); }));
}

TEST_CASE("EliteNodes.ForeignExpressionAndSplicing") {
    Registry r;
    registerEliteNodes(r);
    r.define({"SQL.Param", {"Elite.Expr"}, {{"input", Type::Child, "Elite.Expr"}}});
    Identifier x(r, "age");
    Expr sql(r.make("SQL.Param", {{Value(x.node())}}));
    CallExpr call(r, Identifier(r, "run"), {sql});
    CHECK_EQ(call.arguments()[0].node(), sql.node());
    QuoteExpr fragment(r, ListNode(r, {SpliceExpr(r, call), NamedType(r, "Int")}));
    CHECK(fragment.fragment().as<ListNode>().items()[0].is<SpliceExpr>());
    CHECK(throwsInvalidArgument([&] { (void)IndexExpr(r, x, {}); }));
    CHECK(throwsInvalidArgument([&] { (void)r.replace(*call.node(), "callee", {Value(Block(r, {}).node())}); }));
}
}
