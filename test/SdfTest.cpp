#include "Parser/EliteGrammar.h"
#include "Sdf.h"
#include <zeroerr.h>
#include <filesystem>

using Elite::Sdf::Grammar;

TEST_CASE("SDF3 independent modules and indirect ambiguity")
{
    Grammar grammar;
    for (auto name : {"Base", "Both", "Conflict", "Ref", "Wrap"}) {
        auto path = std::filesystem::path(SDF_CASES) / (std::string(name) + ".sdf3");
        CHECK_EQ(grammar.loadFile(path), name);
    }
    auto both = grammar.compile("Both");
    std::string text = " ( r ) ";
    CHECK_EQ(both.parseForest(text).tree(text), "Wrap(Ref())");
    CHECK(!both.parseForest("(r)x").accepted());
    auto conflict = grammar.compile("Conflict").parseForest("(r)");
    REQUIRE(conflict.accepted());
    CHECK(conflict.ambiguous());
    CHECK(conflict.ambiguity().find("Ref.sdf3:") != std::string::npos);
    CHECK(conflict.ambiguity().find("Conflict.sdf3:") != std::string::npos);
    CHECK_THROWS(conflict.tree("(r)"));
    CHECK(!both.parseForest("(r)").ambiguous());
}

TEST_CASE("SDF3 recursive composition and isolation")
{
    Grammar g;
    g.loadSource({"Data.sdf3", R"(module Data
context-free sorts Value Element Items
lexical syntax
  Number = [0-9]+
context-free syntax
  Value.Num = Number
  Value.Array = "[" Items "]"
  Items = Element
  Items = Items "," Element
  Element = Value
)"});
    g.loadSource({"Binding.sdf3", R"(module Binding
imports Data
lexical syntax
  Id = [a-z]+
context-free syntax
  Value.Ref = "$" Id
)"});
    g.loadSource({"Spread.sdf3", R"(module Spread
imports Data
context-free syntax
  Element.Many = "..." Value
)"});
    g.loadSource({"Both.sdf3", "module Both\nimports Binding Spread\n"});
    g.loadSource({"Reverse.sdf3", "module Reverse\nimports Spread Binding\n"});
    auto plain = g.compile("Data", "Value");
    auto binding = g.compile("Binding", "Value");
    auto spread = g.compile("Spread", "Value");
    auto combined = g.compile("Both", "Value");
    auto reverse = g.compile("Reverse", "Value");
    auto matrix = [&](std::string text, bool a, bool b, bool c, bool d) {
        CHECK_EQ(plain.parseForest(text).accepted(), a);
        CHECK_EQ(binding.parseForest(text).accepted(), b);
        CHECK_EQ(spread.parseForest(text).accepted(), c);
        CHECK_EQ(combined.parseForest(text).accepted(), d);
        CHECK_EQ(reverse.parseForest(text).accepted(), d);
        if (d)
            CHECK_EQ(combined.parseForest(text).tree(text), reverse.parseForest(text).tree(text));
    };
    matrix("[1,[2]]", true, true, true, true);
    matrix("[[$xs]]", false, true, false, true);
    matrix("[...[1,2]]", false, false, true, true);
    matrix("[...$xs]", false, false, false, true);
    matrix("...$xs", false, false, false, false);
    CHECK_EQ(combined.parseForest("[...$xs]").tree("[...$xs]"), "Array(Many(Ref(xs)))");
}

TEST_CASE("SGLR priority at recursive positions and group reachability")
{
    Grammar g;
    g.loadSource({"Core.sdf3", R"sdf(module Core
context-free sorts Expr
lexical syntax
  ID = [a-z]+
context-free syntax
  Expr = ID
  Expr = "(" Expr ")" {bracket}
  Expr.Plus = Expr "+" Expr {left}
  Expr.Times = Expr "*" Expr {left}
context-free priorities
  {Expr.Times} > {Expr.Plus}
)sdf"});
    g.loadSource({"Pow.sdf3", R"(module Pow
imports Core
context-free syntax
  Expr.Pow = Expr "**" Expr {group Exponent, right}
)"});
    g.loadSource({"Fact.sdf3", R"(module Fact
imports Core
context-free syntax
  Expr.Fact = Expr "!" {group Postfix}
)"});
    g.loadSource({"Loose.sdf3", "module Loose\nimports Fact Pow\ncontext-free priorities\nPostfix > Product\nExponent > Product"});
    g.loadSource({"Tight.sdf3", "module Tight\nimports Loose\ncontext-free priorities\nPostfix > Middle > Exponent"});
    g.loadSource({"Cycle.sdf3", "module Cycle\nimports Tight\ncontext-free priorities\nExponent > Postfix"});
    CHECK_THROWS(g.compile("Cycle", "Expr"));
    CHECK(g.compile("Loose", "Expr").parseForest("a**b!").ambiguous());
    auto parser = g.compile("Tight", "Expr");
    auto tree = [&](std::string text) { return parser.parseForest(text).tree(text); };
    CHECK_EQ(tree("a**b!"), "Pow(a, Fact(b))");
    CHECK_EQ(tree("(a**b)!"), "Fact(Pow(a, b))");
    CHECK_EQ(tree("a**b**c"), "Pow(a, Pow(b, c))");
    CHECK_EQ(tree("a+b*c+d"), "Plus(Plus(a, Times(b, c)), d)");
}

TEST_CASE("SDF3 character restrictions and rejection")
{
    Grammar g;
    g.loadSource({"Words.sdf3", R"(module Words
context-free start-symbols Pair
context-free sorts Pair
lexical syntax
  LAYOUT = [\ ]
  ID = [a-z]+
  ID = "if" {reject}
lexical restrictions
  ID -/- [a-z]
context-free syntax
  Pair.Pair = ID ID
)"});
    auto parser = g.compile("Words");
    CHECK(!parser.parseForest("abc").accepted());
    CHECK(!parser.parseForest("if a").accepted());
    CHECK_EQ(parser.parseForest("iff abc").tree("iff abc"), "Pair(iff, abc)");
}

TEST_CASE("SGLR qualified embedding with independent layout")
{
    Grammar g;
    g.loadSource({"SQL.sdf3", R"(module SQL
context-free sorts Expr
lexical syntax
  LAYOUT = [\ ]
context-free syntax
  Expr.Enabled = "enabled"
  Expr.And = Expr "AND" Expr {left}
)"});
    g.loadSource({"Verilog.sdf3", R"(module Verilog
context-free sorts Expr
lexical syntax
  LAYOUT = [\ \t]
  ID = [a-z]+
  Hex = "8'h" [A-F0-9]+
context-free syntax
  Expr = ID
  Expr = Hex
  Expr.Concat = "{" Expr "," Expr "}"
  Expr.Eq = Expr "==" Expr {non-assoc}
)"});
    g.loadSource({"App.sdf3", R"sdf(module App
imports SQL Verilog
context-free start-symbols SQL.Expr
context-free syntax
  SQL.Expr.Signal = "verilog(s)" "{" embed(Verilog.Expr) "}"
)sdf"});
    auto parser = g.compile("App");
    std::string text = "verilog(s) {\t{hi, lo} == 8'hA5 } AND enabled";
    CHECK_EQ(parser.parseForest(text).tree(text), "And(Signal(Eq(Concat(hi, lo), 8'hA5)), Enabled())");
    CHECK(!parser.parseForest("verilog(s) { hi lo }").accepted());
    auto missing = parser.parseForest("verilog(s) { hi");
    CHECK(!missing.accepted());
    CHECK_EQ(missing.offset(), std::string("verilog(s) { hi").size());
    CHECK(!g.compile("SQL", "Expr").parseForest(text).accepted());
}

TEST_CASE("SDF3 lists, optional syntax and complete consumption")
{
    Grammar g;
    g.loadSource({"List.sdf3", R"(module List
context-free sorts List
context-free start-symbols List
lexical syntax
  Number = [0-9]+
  LAYOUT = [\ ]
context-free syntax
  List.Items = "[" {Number ","}* "]" ";"?
)"});
    auto parser = g.compile("List");
    CHECK_EQ(parser.parseForest("[]").tree("[]"), "Items()");
    CHECK_EQ(parser.parseForest("[ ]").tree("[ ]"), "Items()");
    CHECK_EQ(parser.parseForest("[ 1 ] ").tree("[ 1 ] "), "Items(1)");
    std::string text = "[12, 3 ,4];";
    CHECK_EQ(parser.parseForest(text).tree(text), "Items(12, 3, 4)");
    CHECK(!parser.parseForest("[1,]").accepted());
    CHECK(!parser.parseForest("[1];;").accepted());
}

TEST_CASE("SDF3 invalid grammar diagnostics")
{
    Grammar g;
    g.loadSource({"A.sdf3", "module A\nimports B"});
    g.loadSource({"B.sdf3", "module B\nimports A"});
    CHECK_THROWS(g.compile("A"));
    CHECK_THROWS(g.loadSource({"A.sdf3", "module A"}));
    CHECK_THROWS(g.loadSource({"Bad.sdf3", "module Bad\nlexical syntax\nID = [abc"}));
    g.loadSource({"Cycle.sdf3", "module Cycle\ncontext-free sorts X Y\ncontext-free syntax\nX = Y\nY = X"});
    CHECK_THROWS(g.compile("Cycle", "X"));
    g.loadSource({"Unknown.sdf3", "module Unknown\ncontext-free sorts X\ncontext-free syntax\nX = Undefined"});
    CHECK_THROWS(g.compile("Unknown", "X"));
}

TEST_CASE("SDF3 competing interpretations survive identical spelling")
{
    Grammar g;
    g.loadSource({"Base.sdf3", "module Base\ncontext-free sorts Value\nlexical syntax\nID = [a-z]+"});
    g.loadSource({"Binding.sdf3", "module Binding\nimports Base\ncontext-free syntax\nValue.Local = \"$\" ID"});
    g.loadSource({"Env.sdf3", "module Env\nimports Base\ncontext-free syntax\nValue.Environment = \"$\" ID"});
    g.loadSource({"Both.sdf3", "module Both\nimports Binding Env"});
    auto result = g.compile("Both", "Value").parseForest("$xs");
    REQUIRE(result.accepted());
    auto diagnostic = result.ambiguity();
    CHECK(diagnostic.find("Binding.sdf3:4:") != std::string::npos);
    CHECK(diagnostic.find("Env.sdf3:4:") != std::string::npos);
    CHECK_EQ(g.compile("Binding", "Value").parseForest("$xs").tree("$xs"), "Local(xs)");
}

TEST_CASE("SGLR deep priority through indirect recursive slots")
{
    Grammar g;
    g.loadSource({"Indirect.sdf3", R"sdf(module Indirect
context-free sorts E Arg Inner
context-free start-symbols E
lexical syntax
  Name = [a-z]
  LAYOUT = [\ ]
context-free syntax
  E = Name
  E.Sum = E "+" E {left}
  E.Product = Arg "*" Arg {left}
  Arg = Inner
  Inner = E
  E = "(" E ")" {bracket}
context-free priorities
  {E.Product} > {E.Sum}
)sdf"});
    auto p = g.compile("Indirect");
    auto tree = [&](std::string text) { return p.parseForest(text).tree(text); };
    CHECK_EQ(tree("a + b * c"), "Sum(a, Product(b, c))");
    CHECK_EQ(tree("a * b + c"), "Sum(Product(a, b), c)");
    CHECK_EQ(tree("a * (b + c)"), "Product(a, Sum(b, c))");
    CHECK_EQ(tree("a*b*c"), "Product(Product(a, b), c)");
}

TEST_CASE("SGLR deep prefix and postfix conflicts respect direction")
{
    Grammar g;
    g.loadSource({"Prefix.sdf3", R"sdf(module Prefix
context-free sorts E
context-free start-symbols E
lexical syntax
  Name = [a-z]
context-free syntax
  E = Name
  E.Pow = E "^" E {right}
  E.Neg = "-" E
  E.Mark = E "!"
  E.Wrap = "~" E
  E.End = E "?"
  E = "(" E ")" {bracket}
context-free priorities
  {E.Pow} > {E.Neg}
  {E.Pow} > {E.Mark}
)sdf"});
    auto p = g.compile("Prefix");
    auto tree = [&](std::string text) { return p.parseForest(text).tree(text); };
    CHECK_EQ(tree("~-a^b"), "Wrap(Neg(Pow(a, b)))");
    CHECK_EQ(tree("a^b!?"), "End(Mark(Pow(a, b)))");
    CHECK_EQ(tree("a^-b"), "Pow(a, Neg(b))");
    CHECK_EQ(tree("a!^b"), "Pow(Mark(a), b)");
    CHECK(p.parseForest("~(-a)^b").ambiguous());
    CHECK_EQ(tree("(~-a)^b"), "Pow(Wrap(Neg(a)), b)");
}

TEST_CASE("SGLR dangling else looks through intervening statements")
{
    Grammar g;
    g.loadSource({"Statements.sdf3", R"(module Statements
context-free sorts S
context-free start-symbols S
context-free syntax
  S.Skip = "x"
  S.If = "i" S
  S.IfElse = "i" S "e" S
  S.While = "w" S
  S.Block = "{" S "}" {bracket}
context-free priorities
  {S.IfElse} > {S.If}
)"});
    auto p = g.compile("Statements");
    auto tree = [&](std::string text) { return p.parseForest(text).tree(text); };
    CHECK_EQ(tree("iwixex"), "If(While(IfElse(Skip(), Skip())))");
    CHECK_EQ(tree("iw{ix}ex"), "IfElse(While(Block(If(Skip()))), Skip())");
    CHECK_EQ(tree("ixeix"), "IfElse(Skip(), If(Skip()))");
}

TEST_CASE("SGLR repair budget and original source ranges")
{
    Grammar g;
    g.loadSource({"List.sdf3", R"(module List
context-free sorts List
context-free start-symbols List
lexical syntax
  Number = [0-9]+
  LAYOUT = [\ ]
context-free syntax
  List.Items = "[" {Number ","}+ "]"
)"});
    auto p = g.compile("List");
    auto valid = p.recover("[1,2]");
    CHECK(valid.accepted());
    CHECK(!valid.recovered());
    std::string text = "[1,?2,3";
    CHECK(!p.parseForest(text).accepted());
    CHECK(p.recover(text, 0).roots().empty());
    CHECK(p.recover(text, 1).roots().empty());
    auto result = p.recover(text, 2);
    REQUIRE(result.recovered());
    CHECK(!result.accepted());
    REQUIRE(result.repairs().size() == 2u);
    CHECK_EQ(result.repairs()[0].begin, 3u);
    CHECK_EQ(result.repairs()[0].end, 4u);
    CHECK_EQ(result.repairs()[1].begin, text.size());
    CHECK_EQ(result.repairs()[1].end, text.size());
    CHECK_EQ(result.repairs()[1].expected, "]");
    CHECK_EQ(result.tree(text), "Items(1, 2, 3)");
    auto comma = p.recover("[1 2]", 1);
    REQUIRE(comma.recovered());
    CHECK_EQ(comma.repairs().front().expected, ",");
    CHECK_EQ(comma.tree("[1 2]"), "Items(1, 2)");
    CHECK(!p.parseForest(text).accepted());
}

TEST_CASE("SDF3 explicit recovery productions are strictly opt-in")
{
    Grammar g;
    g.loadSource({"Words.sdf3", R"(module Words
context-free sorts Start X Y Z
context-free start-symbols Start
context-free syntax
  Start.Start = X Y Z
  X.X = "x"
  Y.Y = "y"
  Y.INSERTION = {recover}
  Y.WATER = "?" {recover}
  Z.Z = "z"
)"});
    auto p = g.compile("Words");
    CHECK(!p.parseForest("xz").accepted());
    CHECK(!p.parseForest("x?z").accepted());
    auto missing = p.recover("xz", 1);
    REQUIRE(missing.recovered());
    CHECK_EQ(missing.tree("xz"), "Start(X(), INSERTION(), Z())");
    CHECK_EQ(missing.repairs().front().begin, 1u);
    CHECK_EQ(missing.repairs().front().expected, "Words.Y");
    auto water = p.recover("x?z", 1);
    REQUIRE(water.recovered());
    CHECK_EQ(water.tree("x?z"), "Start(X(), WATER(), Z())");
    CHECK_EQ(water.repairs().front().end, 2u);
    CHECK(p.recover("xy").roots().empty());
}

TEST_CASE("SGLR dangling prefix follows the left boundary")
{
    Grammar g;
    g.loadSource({"Reverse.sdf3", R"(module Reverse
context-free sorts S
context-free start-symbols S
context-free syntax
  S.Skip = "x"
  S.If = S "i"
  S.IfElse = S "e" S "i"
  S.While = S "w"
context-free priorities
  {S.IfElse} > {S.If}
)"});
    auto parser = g.compile("Reverse");
    CHECK_EQ(parser.parseForest("xexiwi").tree("xexiwi"), "If(While(IfElse(Skip(), Skip())))");
}

TEST_CASE("SGLR recovery preserves deep constraints and bracket boundaries")
{
    Grammar g;
    g.loadSource({"Expr.sdf3", R"sdf(module Expr
context-free sorts E Arg
context-free start-symbols E
lexical syntax
  ID = [a-z]
context-free syntax
  E = ID
  E = "(" E ")" {bracket}
  E.Add = E "+" E {left}
  E.Mul = Arg "*" Arg {left}
  Arg = E
context-free priorities
  {E.Mul} > {E.Add}
)sdf"});
    auto p = g.compile("Expr");
    std::string text = "(a+b*c";
    auto fixed = p.recover(text, 1);
    REQUIRE(fixed.recovered());
    CHECK(!fixed.accepted());
    CHECK(fixed.ambiguous());
    CHECK_THROWS(fixed.tree(text));
    auto strict = p.parseForest("(a+b*c)");
    CHECK_EQ(strict.tree("(a+b*c)"), "Add(a, Mul(b, c))");
    text = "((a+b)";
    fixed = p.recover(text, 1);
    REQUIRE(fixed.recovered());
    CHECK_EQ(fixed.repairs().front().expected, ")");
}

TEST_CASE("SDF3 named source outlives the caller and retains declaration spans")
{
    Grammar g;
    const std::string prefix = "// header\r\nmodule Words\r\ncontext-free sorts S\r\n"
                               "context-free syntax\r\n  ";
    const std::string rule = "S.Word = \"ok\"";
    auto name = g.loadSource({.name = "virtual/demo.sdf3", .text = prefix + rule + "  // end\r\n"});
    CHECK_EQ(name, "Words");
    auto result = g.compile(name, "S").parseForest("ok");
    REQUIRE(result.accepted());
    const auto& root = result.node(result.roots().front());
    REQUIRE(root.derivations.size() == 1u);
    const auto& children = root.derivations.front().children;
    REQUIRE(children.size() == 3u);
    const auto& word = result.node(children[1]);
    const auto& ruleInfo = result.production(children[1]);
    CHECK(ruleInfo.kind == Elite::Sdf::NodeKind::Syntax);
    CHECK_EQ(ruleInfo.origin.module, name);
    CHECK_EQ(ruleInfo.origin.source, "virtual/demo.sdf3");
    CHECK_EQ(ruleInfo.origin.begin.offset, prefix.size());
    CHECK_EQ(ruleInfo.origin.end.offset, prefix.size() + rule.size());
    CHECK_EQ(ruleInfo.origin.begin.line, 5u);
    CHECK_EQ(ruleInfo.origin.begin.column, 3u);
    CHECK_EQ(ruleInfo.origin.end.column, 3u + rule.size());
    CHECK_EQ(word.begin, 0u);
    CHECK_EQ(word.end, 2u);
}

TEST_CASE("SDF3 loading and linking diagnostics include source coordinates")
{
    Grammar g;
    CHECK_THROWS(g.loadFile(std::filesystem::path(SDF_CASES) / "missing-file.sdf3"));
    CHECK_THROWS(g.loadSource({"", "module A"}));
    auto diagnostic = [&](auto operation) -> std::string {
        try {
            operation();
        } catch (const std::invalid_argument& error) {
            return error.what();
        }
        return {};
    };
    auto malformed = diagnostic([&] {
        g.loadSource({"inline", "module Broken\nlexical syntax\n  ID = [a-z"});
    });
    CHECK(malformed.find("inline:3:8") != std::string::npos);
    g.loadSource({"first", "module Broken\n  imports Missing"});
    auto duplicate = diagnostic([&] { g.loadSource({"second", "module Broken"}); });
    CHECK(duplicate.find("first:1:1") != std::string::npos);
    CHECK(duplicate.find("second:1:1") != std::string::npos);
    auto missing = diagnostic([&] { g.compile("Broken"); });
    CHECK(missing.find("first:2:3") != std::string::npos);
}

TEST_CASE("SDF3 repairs are indexed independently of node kind")
{
    Grammar g;
    auto name = g.loadSource({"snippet", "module Demo\ncontext-free sorts S\n"
        "context-free syntax\nS.Pair = \"a\" \";\""});
    auto parser = g.compile(name, "S");
    CHECK(parser.parseForest("a;").repairs().empty());
    auto result = parser.recover("a", 1);
    REQUIRE(result.recovered());
    REQUIRE(result.repairs().size() == 1u);
    const auto& repair = result.repairs().front();
    auto id = repair.node;
    REQUIRE(result.repairFor(id) != nullptr);
    CHECK(result.repairFor(id) == &repair);
    CHECK_EQ(result.repairFor(id)->expected, repair.expected);
    const auto& inserted = result.node(id);
    CHECK(result.production(id).kind == Elite::Sdf::NodeKind::Synthetic);
    CHECK_EQ(repair.begin, inserted.begin);
    CHECK_EQ(repair.expected, ";");
    CHECK_EQ(result.production(repair.node).origin.source, "snippet");
    CHECK_EQ(result.production(repair.node).origin.begin.line, 4u);
}

TEST_CASE("SDF3 result copies share immutable nodes and outlive the parser")
{
    auto saved = [&] {
        Grammar g;
        auto name = g.loadSource({"inline", "module T\ncontext-free sorts S\n"
            "context-free syntax\nS.Pair = \"a\" \";\""});
        auto parser = g.compile(name, "S");
        auto original = parser.recover("a", 1);
        auto copy = original;
        REQUIRE(copy.recovered());
        auto root = copy.roots().front();
        CHECK(&copy.node(root) == &original.node(root));
        CHECK(copy.repairs().data() == original.repairs().data());
        CHECK(copy.roots().data() == original.roots().data());
        return copy;
    }();
    CHECK_EQ(saved.tree("a"), "Pair()");
    CHECK_EQ(saved.repairs().front().expected, ";");
    CHECK(!saved.error().empty());
}

TEST_CASE("SDF3 failed results release partial reductions and keep the diagnostic")
{
    Grammar g;
    auto name = g.loadSource({"inline", "module T\ncontext-free sorts S A\n"
        "context-free syntax\nS.Pair = A \";\"\nA.A = \"a\""});
    auto result = g.compile(name, "S").parseForest("a");
    CHECK(result.roots().empty());
    CHECK(result.repairs().empty());
    CHECK_EQ(result.offset(), 1u);
    CHECK(!result.error().empty());
    CHECK_THROWS(result.node({0}));
}

TEST_CASE("SDF3 repeated occurrences share a production but keep their input ranges")
{
    Grammar g;
    auto name = g.loadSource({"pairs.sdf3", R"(module Pairs
context-free sorts Pair Item
context-free syntax
  Pair.Two = Item "," Item
  Item.X = "x"
)"});
    auto parser = g.compile(name, "Pair");
    auto a = parser.parseForest("x,x");
    auto b = parser.parseForest("x,x");
    REQUIRE(a.accepted());
    REQUIRE(b.accepted());
    auto items = [](const auto& result) {
        const auto& root = result.node(result.roots().front());
        auto pair = root.derivations.front().children.at(1);
        return result.node(pair).derivations.front().children;
    };
    auto children = items(a);
    auto first = children.at(0);
    auto second = children.back();
    CHECK(first.index != second.index);
    CHECK_EQ(a.node(first).begin, 0u);
    CHECK_EQ(a.node(second).begin, 2u);
    CHECK(&a.production(first) == &a.production(second));
    CHECK(&a.production(first) == &b.production(items(b).at(0)));
    CHECK_EQ(a.production(first).constructor, "X");
    CHECK_EQ(a.tree("x,x"), "Two(X(), X())");
}

TEST_CASE("SDF3 compaction drops dead ends and retains every alternative")
{
    Grammar g;
    auto name = g.loadSource({"choices", R"(module Choices
context-free sorts S A B
context-free syntax
  S.First = A
  S.Second = A
  S.Dead = B "!"
  A.Live = "x"
  B.Unused = "x"
)"});
    auto r = g.compile(name, "S").parseForest("x");
    REQUIRE(r.accepted());
    CHECK(r.ambiguous());
    std::vector<bool> seen(r.nodeCount());
    std::vector<Elite::Sdf::NodeId> pending(r.roots().begin(), r.roots().end());
    size_t shared = 0;
    while (!pending.empty()) {
        auto id = pending.back();
        pending.pop_back();
        if (seen.at(id.index))
            continue;
        seen[id.index] = true;
        const auto& production = r.production(id);
        CHECK(production.constructor != "Unused");
        if (production.constructor == "Live")
            ++shared;
        for (const auto& branch : r.node(id).derivations)
            pending.insert(pending.end(), branch.children.begin(), branch.children.end());
    }
    CHECK_EQ(shared, 1u);
    for (bool reachable : seen)
        CHECK(reachable);
}

TEST_CASE("Ownership package grammar composes with Elite")
{
    Grammar grammar;
    Elite::Sdf::AstBindings bindings;
    Elite::Sdf::loadElite(grammar, bindings);
    auto base = grammar.compile("Elite");
    auto module = grammar.loadFile(std::filesystem::path(OWNERSHIP_GRAMMAR));
    auto parser = grammar.compile(module);
    for (auto source : {
        "func bump(n: mut ref Int) -> Int { n += 1; return n; }",
        "func read(n: ref Int) -> Int { return n; }",
        "let view = ref file.buffer; let next := file; read(view);",
        "let p = mut ref items[i]; p += 1; dest := src;",
        "bump(mut ref counter); read(ref counter);"
    }) {
        auto forest = parser.parseForest(source);
        CHECK(forest.accepted());
        CHECK(!forest.ambiguous());
        CHECK(!base.parseForest(source).accepted());
    }
    auto ordinary = parser.parseForest("let refresh = ref(mutable) & mask; if (a && b) { *p = refresh; }");
    CHECK(ordinary.accepted());
    CHECK(!ordinary.ambiguous());
    CHECK(!parser.parseForest("let p = ref 42;").accepted());
    CHECK(!parser.parseForest("let p = mut ref 42;").accepted());
    CHECK(!parser.parseForest("42 := src;").accepted());
}
