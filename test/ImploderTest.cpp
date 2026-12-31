#include "Parser/Sdf.h"
#include "AST/EliteNodes.h"
#include <zeroerr.h>
#include <type_traits>

using namespace Elite;

TEST_CASE("Imploder builds typed Elite nodes with precedence, injections and rewrites")
{
    Sdf::Grammar grammar;
    auto module = grammar.loadSource({"arithmetic", R"sdf(module Elite
context-free sorts Expr
context-free start-symbols Expr
lexical syntax
  LAYOUT = [\ ]
  INT = [0-9]+
  ID = [a-z]+
context-free syntax
  Expr.IntLiteral = INT
  Expr.Identifier = ID
  Expr.Paren = "(" Expr ")" {bracket}
  Expr.Add = Expr "+" Expr {left}
  Expr.Mul = Expr "*" Expr {left}
context-free priorities
  {Expr.Mul} > {Expr.Add}
)sdf"});
    Sdf::AstBindings bindings;
    bindings.constructors["Elite.Expr.Add"] = {"Elite.BinaryExpr", {{"op", "+"}}};
    bindings.constructors["Elite.Expr.Mul"] = {"Elite.BinaryExpr", {{"op", "*"}}};
    auto parser = grammar.compile(module, {}, bindings);
    static_assert(std::is_same_v<decltype(parser.parse("")), AST::NodeRef>);
    AST::BinaryExpr add(parser.parse("x + 2 * 3"));
    CHECK_EQ(add.op(), "+");
    CHECK_EQ(add.left().as<AST::Identifier>().name(), "x");
    auto product = add.right().as<AST::BinaryExpr>();
    CHECK_EQ(product.op(), "*");
    CHECK_EQ(product.right().as<AST::IntLiteral>().value(), 3);
    auto updated = add.withRight(bindings.registry, AST::IntLiteral(bindings.registry, 7));
    CHECK_EQ(updated.right().as<AST::IntLiteral>().value(), 7);
    CHECK_EQ(add.right().node(), product.node());
    CHECK_EQ(AST::BinaryExpr(parser.parse("(1 + 2) * 3")).op(), "*");
    CHECK_THROWS(parser.parse("9223372036854775808"));
}

TEST_CASE("Imploder preserves empty and repeated fields in schema order")
{
    Sdf::Grammar grammar;
    auto module = grammar.loadSource({"calls", R"sdf(module Elite
context-free sorts Expr Stmt
lexical syntax
  ID = [a-z]
context-free syntax
  Expr.Identifier = ID
  Expr.CallExpr = Expr "(" {Expr ","}* ")"
  Stmt.ReturnStmt = "return" Expr? ";"?
)sdf"});
    auto p = grammar.compile(module, "Stmt");
    CHECK(!AST::ReturnStmt(p.parse("return;")).value());
    auto call = AST::ReturnStmt(p.parse("returnf(a,b);")).value().value().as<AST::CallExpr>();
    CHECK_EQ(call.callee().as<AST::Identifier>().name(), "f");
    REQUIRE(call.arguments().size() == 2u);
    CHECK_EQ(call.arguments()[1].as<AST::Identifier>().name(), "b");
    CHECK(AST::ReturnStmt(p.parse("returnf()")).value().value().as<AST::CallExpr>().arguments().empty());
}

TEST_CASE("Imploder returns independent ASTs for third party grammar extensions")
{
    auto ast = [] {
        Sdf::Grammar g;
        g.loadSource({"base", "module Base\ncontext-free sorts E\ncontext-free syntax\nE.Wrap = \"(\" E \")\""});
        g.loadSource({"ext", "module Ext\nimports Base\nlexical syntax\nID = [a-z]+\ncontext-free syntax\nE.Ref = \"$\" ID"});
        return g.compile("Ext", "E").parse(std::string("($name)"));
    }();
    CHECK_EQ(ast->schema().kind, "Base.E.Wrap");
    auto ref = ast->one("children").asChild();
    CHECK_EQ(ref->schema().kind, "Base.E.Ref");
    CHECK_EQ(ref->one("children").asChild()->one("text").asText(), "name");
}

TEST_CASE("Imploder validates custom schemas and rejects nonunique or invalid input")
{
    Sdf::Grammar g;
    auto name = g.loadSource({"test", R"(module Names
context-free sorts E
lexical syntax
  ID = [a-z]+
context-free syntax
  E.Name = ID
  E.Other = "x"
)"});
    Sdf::AstBindings b;
    b.registry.define({"Names.Name", {"Elite.Expr", "Elite.Syntax"}, {{"name", AST::Type::Text, {}}}});
    auto parser = g.compile(name, "E", b);
    CHECK_EQ(parser.parse("abc")->one("name").asText(), "abc");
    CHECK(parser.parseForest("x").ambiguous());
    CHECK_THROWS(parser.parse("x"));
    CHECK_THROWS(parser.parse("abc!"));
    CHECK(parser.recover("abc!", 1).recovered());
    b.constructors["Names.E.Name"] = {"Elite.NullLiteral", {}};
    CHECK_THROWS(g.compile(name, "E", b).parse("abc"));
    b.constructors["Names.E.Name"] = {"Elite.Identifier", {}, {1}};
    CHECK_THROWS(g.compile(name, "E", b));
    b.constructors["Names.E.Name"] = {"Elite.Identifier", {}, {0, 0}};
    CHECK_THROWS(g.compile(name, "E", b));
    b.constructors["Names.E.Name"] = {"Elite.Identifier", {{"wrong", "x"}}};
    CHECK_THROWS(g.compile(name, "E", b));
}

TEST_CASE("Imploder embeds a typed Elite expression in an independently registered SQL node")
{
    Sdf::Grammar g;
    g.loadSource({"elite", R"(module Elite
context-free sorts Expr
lexical syntax
  Number = [0-9]+
context-free syntax
  Expr.IntLiteral = Number
)"});
    g.loadSource({"sql", R"(module SQL
imports Elite
context-free sorts Query
context-free start-symbols Query
context-free syntax
  Query.Param = "$" "{" embed(Elite.Expr) "}"
)"});
    Sdf::AstBindings bindings;
    bindings.registry.define({"SQL.Param", {"Elite.Syntax"}, {{"value", AST::Type::Child, "Elite.Expr"}}});
    auto parser = g.compile("SQL", {}, bindings);
    auto node = parser.parse("${42}");
    CHECK_EQ(node->schema().kind, "SQL.Param");
    CHECK_EQ(AST::IntLiteral(node->one("value").asChild()).value(), 42);
    CHECK_THROWS(parser.parse("${42"));
    CHECK(parser.recover("${42", 1).recovered());
}
