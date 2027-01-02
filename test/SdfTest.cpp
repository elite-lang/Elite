#include "Parser/EliteGrammar.h"
#include "Sdf.h"
#include <zeroerr.h>
#include <filesystem>

using Elite::Sdf::Grammar;

TEST_CASE("Elite syntax independent modules and indirect ambiguity")
{
    Grammar grammar;
    for (auto name : {"Base", "Both", "Conflict", "Ref", "Wrap"}) {
        auto path = std::filesystem::path(SDF_CASES) / (std::string(name) + ".e");
        CHECK_EQ(grammar.loadFile(path), name);
    }
    auto both = grammar.compile("Both");
    std::string text = " ( r ) ";
    CHECK_EQ(both.parseForest(text).tree(text), "Wrap(Ref())");
    CHECK(!both.parseForest("(r)x").accepted());
    auto conflict = grammar.compile("Conflict").parseForest("(r)");
    REQUIRE(conflict.accepted());
    CHECK(conflict.ambiguous());
    CHECK(conflict.ambiguity().find("Ref.e:") != std::string::npos);
    CHECK(conflict.ambiguity().find("Conflict.e:") != std::string::npos);
    CHECK_THROWS(conflict.tree("(r)"));
    CHECK(!both.parseForest("(r)").ambiguous());
}

TEST_CASE("Elite syntax recursive composition and isolation")
{
    Grammar g;
    g.loadSource({"Data.e", R"(syntax Data
sorts Value Element Items
tokens
  Number = [0-9]+
rules
  Value.Num = Number
  Value.Array = "[" Items "]"
  Items = Element
  Items = Items "," Element
  Element = Value
)"});
    g.loadSource({"Binding.e", R"(syntax Binding
use Data
tokens
  Id = [a-z]+
rules
  Value.Ref = "$" Id
)"});
    g.loadSource({"Spread.e", R"(syntax Spread
use Data
rules
  Element.Many = "..." Value
)"});
    g.loadSource({"Both.e", "syntax Both\nuse Binding Spread\n"});
    g.loadSource({"Reverse.e", "syntax Reverse\nuse Spread Binding\n"});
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
    g.loadSource({"Core.e", R"sdf(syntax Core
sorts Expr
tokens
  ID = [a-z]+
rules
  Expr = ID
  Expr = "(" Expr ")" {bracket}
  Expr.Plus = Expr "+" Expr {left}
  Expr.Times = Expr "*" Expr {left}
priorities
  {Expr.Times} > {Expr.Plus}
)sdf"});
    g.loadSource({"Pow.e", R"(syntax Pow
use Core
rules
  Expr.Pow = Expr "**" Expr {group Exponent, right}
)"});
    g.loadSource({"Fact.e", R"(syntax Fact
use Core
rules
  Expr.Fact = Expr "!" {group Postfix}
)"});
    g.loadSource({"Loose.e", "syntax Loose\nuse Fact Pow\npriorities\nPostfix > Product\nExponent > Product"});
    g.loadSource({"Tight.e", "syntax Tight\nuse Loose\npriorities\nPostfix > Middle > Exponent"});
    g.loadSource({"Cycle.e", "syntax Cycle\nuse Tight\npriorities\nExponent > Postfix"});
    CHECK_THROWS(g.compile("Cycle", "Expr"));
    CHECK(g.compile("Loose", "Expr").parseForest("a**b!").ambiguous());
    auto parser = g.compile("Tight", "Expr");
    auto tree = [&](std::string text) { return parser.parseForest(text).tree(text); };
    CHECK_EQ(tree("a**b!"), "Pow(a, Fact(b))");
    CHECK_EQ(tree("(a**b)!"), "Fact(Pow(a, b))");
    CHECK_EQ(tree("a**b**c"), "Pow(a, Pow(b, c))");
    CHECK_EQ(tree("a+b*c+d"), "Plus(Plus(a, Times(b, c)), d)");
}

TEST_CASE("Elite syntax character restrictions and rejection")
{
    Grammar g;
    g.loadSource({"Words.e", R"(syntax Words
start Pair
sorts Pair
tokens
  LAYOUT = [\ ]
  ID = [a-z]+
  ID = "if" {reject}
restrictions
  ID -/- [a-z]
rules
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
    g.loadSource({"SQL.e", R"(syntax SQL
sorts Expr
tokens
  LAYOUT = [\ ]
rules
  Expr.Enabled = "enabled"
  Expr.And = Expr "AND" Expr {left}
)"});
    g.loadSource({"Verilog.e", R"(syntax Verilog
sorts Expr
tokens
  LAYOUT = [\ \t]
  ID = [a-z]+
  Hex = "8'h" [A-F0-9]+
rules
  Expr = ID
  Expr = Hex
  Expr.Concat = "{" Expr "," Expr "}"
  Expr.Eq = Expr "==" Expr {non-assoc}
)"});
    g.loadSource({"App.e", R"sdf(syntax App
use SQL Verilog
start SQL.Expr
rules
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

TEST_CASE("Elite syntax lists, optional syntax and complete consumption")
{
    Grammar g;
    g.loadSource({"List.e", R"(syntax List
sorts List
start List
tokens
  Number = [0-9]+
  LAYOUT = [\ ]
rules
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

TEST_CASE("Elite syntax invalid grammar diagnostics")
{
    Grammar g;
    g.loadSource({"A.e", "syntax A\nuse B"});
    g.loadSource({"B.e", "syntax B\nuse A"});
    CHECK_THROWS(g.compile("A"));
    CHECK_THROWS(g.loadSource({"A.e", "syntax A"}));
    CHECK_THROWS(g.loadSource({"Bad.e", "syntax Bad\ntokens\nID = [abc"}));
    g.loadSource({"Cycle.e", "syntax Cycle\nsorts X Y\nrules\nX = Y\nY = X"});
    CHECK_THROWS(g.compile("Cycle", "X"));
    g.loadSource({"Unknown.e", "syntax Unknown\nsorts X\nrules\nX = Undefined"});
    CHECK_THROWS(g.compile("Unknown", "X"));
}

TEST_CASE("Elite syntax competing interpretations survive identical spelling")
{
    Grammar g;
    g.loadSource({"Base.e", "syntax Base\nsorts Value\ntokens\nID = [a-z]+"});
    g.loadSource({"Binding.e", "syntax Binding\nuse Base\nrules\nValue.Local = \"$\" ID"});
    g.loadSource({"Env.e", "syntax Env\nuse Base\nrules\nValue.Environment = \"$\" ID"});
    g.loadSource({"Both.e", "syntax Both\nuse Binding Env"});
    auto result = g.compile("Both", "Value").parseForest("$xs");
    REQUIRE(result.accepted());
    auto diagnostic = result.ambiguity();
    CHECK(diagnostic.find("Binding.e:4:") != std::string::npos);
    CHECK(diagnostic.find("Env.e:4:") != std::string::npos);
    CHECK_EQ(g.compile("Binding", "Value").parseForest("$xs").tree("$xs"), "Local(xs)");
}

TEST_CASE("SGLR deep priority through indirect recursive slots")
{
    Grammar g;
    g.loadSource({"Indirect.e", R"sdf(syntax Indirect
sorts E Arg Inner
start E
tokens
  Name = [a-z]
  LAYOUT = [\ ]
rules
  E = Name
  E.Sum = E "+" E {left}
  E.Product = Arg "*" Arg {left}
  Arg = Inner
  Inner = E
  E = "(" E ")" {bracket}
priorities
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
    g.loadSource({"Prefix.e", R"sdf(syntax Prefix
sorts E
start E
tokens
  Name = [a-z]
rules
  E = Name
  E.Pow = E "^" E {right}
  E.Neg = "-" E
  E.Mark = E "!"
  E.Wrap = "~" E
  E.End = E "?"
  E = "(" E ")" {bracket}
priorities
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
    g.loadSource({"Statements.e", R"(syntax Statements
sorts S
start S
rules
  S.Skip = "x"
  S.If = "i" S
  S.IfElse = "i" S "e" S
  S.While = "w" S
  S.Block = "{" S "}" {bracket}
priorities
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
    g.loadSource({"List.e", R"(syntax List
sorts List
start List
tokens
  Number = [0-9]+
  LAYOUT = [\ ]
rules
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

TEST_CASE("Elite syntax explicit recovery productions are strictly opt-in")
{
    Grammar g;
    g.loadSource({"Words.e", R"(syntax Words
sorts Start X Y Z
start Start
rules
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
    g.loadSource({"Reverse.e", R"(syntax Reverse
sorts S
start S
rules
  S.Skip = "x"
  S.If = S "i"
  S.IfElse = S "e" S "i"
  S.While = S "w"
priorities
  {S.IfElse} > {S.If}
)"});
    auto parser = g.compile("Reverse");
    CHECK_EQ(parser.parseForest("xexiwi").tree("xexiwi"), "If(While(IfElse(Skip(), Skip())))");
}

TEST_CASE("SGLR recovery preserves deep constraints and bracket boundaries")
{
    Grammar g;
    g.loadSource({"Expr.e", R"sdf(syntax Expr
sorts E Arg
start E
tokens
  ID = [a-z]
rules
  E = ID
  E = "(" E ")" {bracket}
  E.Add = E "+" E {left}
  E.Mul = Arg "*" Arg {left}
  Arg = E
priorities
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

TEST_CASE("Elite syntax named source outlives the caller and retains declaration spans")
{
    Grammar g;
    const std::string prefix = "// header\r\nsyntax Words\r\nsorts S\r\n"
                               "rules\r\n  ";
    const std::string rule = "S.Word = \"ok\"";
    auto name = g.loadSource({.name = "virtual/demo.e", .text = prefix + rule + "  // end\r\n"});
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
    CHECK_EQ(ruleInfo.origin.source, "virtual/demo.e");
    CHECK_EQ(ruleInfo.origin.begin.offset, prefix.size());
    CHECK_EQ(ruleInfo.origin.end.offset, prefix.size() + rule.size());
    CHECK_EQ(ruleInfo.origin.begin.line, 5u);
    CHECK_EQ(ruleInfo.origin.begin.column, 3u);
    CHECK_EQ(ruleInfo.origin.end.column, 3u + rule.size());
    CHECK_EQ(word.begin, 0u);
    CHECK_EQ(word.end, 2u);
}

TEST_CASE("Elite syntax loading and linking diagnostics include source coordinates")
{
    Grammar g;
    CHECK_THROWS(g.loadFile(std::filesystem::path(SDF_CASES) / "missing-file.e"));
    CHECK_THROWS(g.loadSource({"", "syntax A"}));
    CHECK_THROWS(g.loadSource({"Legacy.e", "module Legacy\ncontext-free syntax"}));
    CHECK_THROWS(g.loadSource({"Bad.e", "syntax Bad\nbind unknown X"}));
    auto diagnostic = [&](auto operation) -> std::string {
        try {
            operation();
        } catch (const std::invalid_argument& error) {
            return error.what();
        }
        return {};
    };
    auto malformed = diagnostic([&] {
        g.loadSource({"inline", "syntax Broken\ntokens\n  ID = [a-z"});
    });
    CHECK(malformed.find("inline:3:8") != std::string::npos);
    g.loadSource({"first", "syntax Broken\n  use Missing"});
    auto duplicate = diagnostic([&] { g.loadSource({"second", "syntax Broken"}); });
    CHECK(duplicate.find("first:1:1") != std::string::npos);
    CHECK(duplicate.find("second:1:1") != std::string::npos);
    auto missing = diagnostic([&] { g.compile("Broken"); });
    CHECK(missing.find("first:2:3") != std::string::npos);
}

TEST_CASE("Elite syntax repairs are indexed independently of node kind")
{
    Grammar g;
    auto name = g.loadSource({"snippet", "syntax Demo\nsorts S\n"
        "rules\nS.Pair = \"a\" \";\""});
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

TEST_CASE("Elite syntax result copies share immutable nodes and outlive the parser")
{
    auto saved = [&] {
        Grammar g;
        auto name = g.loadSource({"inline", "syntax T\nsorts S\n"
            "rules\nS.Pair = \"a\" \";\""});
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

TEST_CASE("Elite syntax failed results release partial reductions and keep the diagnostic")
{
    Grammar g;
    auto name = g.loadSource({"inline", "syntax T\nsorts S A\n"
        "rules\nS.Pair = A \";\"\nA.A = \"a\""});
    auto result = g.compile(name, "S").parseForest("a");
    CHECK(result.roots().empty());
    CHECK(result.repairs().empty());
    CHECK_EQ(result.offset(), 1u);
    CHECK(!result.error().empty());
    CHECK_THROWS(result.node({0}));
}

TEST_CASE("Elite syntax repeated occurrences share a production but keep their input ranges")
{
    Grammar g;
    auto name = g.loadSource({"pairs.e", R"(syntax Pairs
sorts Pair Item
rules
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

TEST_CASE("Elite syntax compaction drops dead ends and retains every alternative")
{
    Grammar g;
    auto name = g.loadSource({"choices", R"(syntax Choices
sorts S A B
rules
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
