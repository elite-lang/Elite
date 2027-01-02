#include "Translater/SourcePackages.h"
#include "AST/EliteNodes.h"
#include "FixtureGrammar.h"
#include <zeroerr.h>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <stdexcept>

namespace {
using namespace Elite;
const std::filesystem::path directory(ELITE_FIXTURES);

std::string source(const char* name)
{
    std::ifstream file(directory / name, std::ios::binary);
    if (!file)
        throw std::runtime_error(std::string("missing fixture: ") + name);
    return std::string(std::istreambuf_iterator<char>(file), {});
}

using fixtures::compile;

TEST_CASE("Line comments accept mixed CRLF and LF without shifting offsets")
{
    const std::string prefix = "// policy\r\n// rule\n";
    AST::Program program(compile().parse(prefix + "func f() -> Int { return 1; }\r\n"));
    REQUIRE(program.statements().size() == 1u);
    CHECK_EQ(program.statements()[0].as<AST::FunctionDecl>().name().node()->source.begin, prefix.size() + 5);
}

TEST_CASE("Ownership: mutable argument addresses the caller's local")
{
    IR::IRContext ctx;
    auto app = directory.parent_path().parent_path() / "examples/ownership/basic";
    auto modules = Translater::compileSource(ctx, app, compile());
    const auto& members = modules.at("examples/ownership/basic/main.e")->members;
    const auto& bump = dynamic_cast<const IR::FunctionDecl&>(*members.at(0));
    const auto& main = dynamic_cast<const IR::FunctionDecl&>(*members.at(2));
    const auto& statements = main.body->statements;
    const auto& count = dynamic_cast<const IR::VariableDeclStmt&>(*statements.at(0));
    const auto& invoke = dynamic_cast<const IR::ExprStmt&>(*statements.at(3));
    const auto& call = dynamic_cast<const IR::DirectCallExpr&>(invoke.expression);
    CHECK(&call.function == &bump.function);
    const auto& address = dynamic_cast<const IR::BorrowExpr&>(*call.arguments.at(0));
    CHECK(&dynamic_cast<const IR::LocalRefExpr&>(address.place).variable == &count.variable);

    const auto& update = dynamic_cast<const IR::ExprStmt&>(*bump.body->statements.at(0));
    const auto& store = dynamic_cast<const IR::AssignExpr&>(update.expression);
    const auto& target = dynamic_cast<const IR::DereferenceExpr&>(store.target);
    CHECK(target.writable);
    const auto& pointer = dynamic_cast<const IR::LoadExpr&>(target.pointer);
    CHECK(&dynamic_cast<const IR::ParameterRefExpr&>(pointer.place).variable == bump.parameters.at(0));
}

TEST_CASE("Ownership: plain caller and legacy callee use the same storage")
{
    IR::IRContext ctx;
    auto app = directory.parent_path().parent_path() / "examples/ownership/interop/main.e";
    auto modules = Translater::compileSource(ctx, app, compile());
    auto first = [&](const char* path) -> const IR::FunctionDecl& {
        return dynamic_cast<const IR::FunctionDecl&>(*modules.at(path)->members.at(0));
    };
    const auto& main = first("examples/ownership/interop/main.e");
    const auto& bump = first("examples/ownership/interop/counters.e");
    const auto& increment = first("examples/ownership/interop/legacy.e");
    const auto& count = dynamic_cast<const IR::VariableDeclStmt&>(*main.body->statements.at(0));
    const auto& stmt = dynamic_cast<const IR::ExprStmt&>(*main.body->statements.at(1));
    const auto& call = dynamic_cast<const IR::DirectCallExpr&>(stmt.expression);
    CHECK(&call.function == &bump.function);
    const auto& arg = dynamic_cast<const IR::BorrowExpr&>(*call.arguments.at(0));
    CHECK(&dynamic_cast<const IR::LocalRefExpr&>(arg.place).variable == &count.variable);

    const auto& ret = dynamic_cast<const IR::ReturnStmt&>(*bump.body->statements.at(0));
    const auto& forward = dynamic_cast<const IR::DirectCallExpr&>(*ret.result);
    CHECK(&forward.function == &increment.function);
    const auto& address = dynamic_cast<const IR::BorrowExpr&>(*forward.arguments.at(0));
    const auto& deref = dynamic_cast<const IR::DereferenceExpr&>(address.place);
    const auto& load = dynamic_cast<const IR::LoadExpr&>(deref.pointer);
    CHECK(&dynamic_cast<const IR::ParameterRefExpr&>(load.place).variable == bump.parameters.at(0));
}

TEST_CASE("Files to AST: statement lists, optional values and call arguments")
{
    AST::Program program(compile().parse(source("program.e")));
    REQUIRE(program.statements().size() == 1u);
    auto statements = program.statements()[0].as<AST::Block>().statements();
    REQUIRE(statements.size() == 2u);
    CHECK(!statements[1].as<AST::ReturnStmt>().value());
    auto call = statements[0].as<AST::ReturnStmt>().value().value().as<AST::CallExpr>();
    CHECK_EQ(call.callee().as<AST::Identifier>().name(), "scale");
    auto args = call.arguments();
    REQUIRE(args.size() == 2u);
    CHECK_EQ(args[0].as<AST::Identifier>().name(), "x");
    auto sum = args[1].as<AST::BinaryExpr>();
    CHECK_EQ(sum.op(), "+");
    CHECK_EQ(sum.left().as<AST::IntLiteral>().value(), 2);
    auto product = sum.right().as<AST::BinaryExpr>();
    CHECK_EQ(product.op(), "*");
    CHECK_EQ(product.left().as<AST::IntLiteral>().value(), 3);
    CHECK_EQ(product.right().as<AST::IntLiteral>().value(), 4);
}

TEST_CASE("Files to AST: isolated operator extension and right associativity")
{
    auto base = compile();
    auto input = source("power_expr.e");
    CHECK_THROWS(base.parse(input));
    AST::Program program(compile(true).parse(input));
    auto product = program.statements().at(0).as<AST::ReturnStmt>().value().value().as<AST::BinaryExpr>();
    CHECK_EQ(product.op(), "*");
    CHECK_EQ(product.left().as<AST::IntLiteral>().value(), 2);
    auto power = product.right().as<AST::BinaryExpr>();
    CHECK_EQ(power.op(), "**");
    CHECK_EQ(power.left().as<AST::IntLiteral>().value(), 3);
    auto exponent = power.right().as<AST::BinaryExpr>();
    CHECK_EQ(exponent.op(), "**");
    CHECK_EQ(exponent.left().as<AST::IntLiteral>().value(), 4);
    CHECK_EQ(exponent.right().as<AST::IntLiteral>().value(), 5);
    CHECK_THROWS(base.parse(input));
}

TEST_CASE("Files to AST: missing delimiter requires an explicit repair")
{
    auto parser = compile();
    auto input = source("missing-close.e");
    CHECK_THROWS(parser.parse(input));
    auto result = parser.recover(input, 1);
    REQUIRE(result.recovered());
    CHECK(!result.accepted());
    REQUIRE(result.repairs().size() == 1u);
    auto& fix = result.repairs().front();
    CHECK_EQ(fix.expected, ")");
    CHECK_EQ(fix.begin, input.find(';'));
    CHECK_EQ(fix.begin, fix.end);
    input.insert(fix.begin, fix.expected);
    AST::Program corrected(parser.parse(input));
    auto call = corrected.statements().at(0).as<AST::ReturnStmt>().value().value().as<AST::CallExpr>();
    CHECK_EQ(call.arguments().size(), 2u);
}
} // namespace

TEST_CASE("Transitive grammar imports preserve Elite import paths and statement boundaries")
{
    Sdf::Grammar grammar;
    Sdf::AstBindings bindings;
    Sdf::loadElite(grammar, bindings);
    grammar.loadSource({"Middle.e", "syntax Middle\nuse Elite\n"});
    grammar.loadSource({"App.e", "syntax App\nuse Middle\n"});
    auto parser = grammar.compile("App", "Program", bindings);
    AST::Program program(parser.parse(
        "import std.io_v2.reader // no semicolon\n"
        "import \"std.io_v2.writer\";\n"
        "imported;"));
    auto statements = program.statements();
    REQUIRE_EQ(statements.size(), 3u);
    CHECK_EQ(statements[0].as<AST::ImportDecl>().path(), "std.io_v2.reader");
    CHECK_EQ(statements[1].as<AST::ImportDecl>().path(), "std.io_v2.writer");
    CHECK_EQ(statements[2].as<AST::ExprStmt>().expression().as<AST::Identifier>().name(), "imported");
}

TEST_CASE("Repeated grammar imports stay unambiguous and reject malformed Elite imports")
{
    Sdf::Grammar grammar;
    Sdf::AstBindings bindings;
    Sdf::loadElite(grammar, bindings);
    grammar.loadSource({"App.e", "syntax App\nuse Elite\nuse Elite\n"});
    auto parser = grammar.compile("App", "Program", bindings);
    auto valid = parser.parseForest("import std.io;");
    REQUIRE(valid.accepted());
    CHECK(!valid.ambiguous());
    CHECK(!parser.parseForest("import std..io;").accepted());
    CHECK(!parser.parseForest("import std.;").accepted());
    CHECK(!parser.parseForest("import \"std.io\"").accepted());
}

TEST_CASE("Package imports share function symbols across a diamond and macro expansion")
{
    using namespace Elite;
    IR::IRContext ctx;
    auto modules = Translater::compileSource(ctx, directory / "packages/app", fixtures::compile());
    REQUIRE_EQ(modules.size(), 4u);
    CHECK_EQ(modules.at("std/math/helpers.e")->members.size(), 1u);
    REQUIRE_EQ(modules.at("app/main.e")->members.size(), 1u);
    const auto& main = dynamic_cast<const IR::FunctionDecl&>(*modules.at("app/main.e")->members.at(0));
    const auto& ret = dynamic_cast<const IR::ReturnStmt&>(*main.body->statements.at(0));
    const auto& call = dynamic_cast<const IR::DirectCallExpr&>(*ret.result);
    CHECK_EQ(&call.function, &modules.at("std/math/api.e")->members.at(0)->symbol);
    const auto& inner = dynamic_cast<const IR::DirectCallExpr&>(*call.arguments.at(0));
    CHECK_EQ(&inner.function, &call.function);
}

TEST_CASE("Package imports restrict visibility and diagnose ambiguous names and cycles")
{
    using namespace Elite;
    auto parser = fixtures::compile();
    Translater::IRTranslate pass;
    IR::IRContext ctx;
    std::map<std::string, std::string> files{
        {"left", "func f() -> Int { return 1; }"},
        {"right", "func f() -> Int { return 2; }"},
        {"bridge", "import left; macro get() { return f(); }"},
        {"hidden", "@private func secret() -> Int { return 4; } macro reveal() { return secret(); }"},
        {"cycle", "import app;"}};
    auto translate = [&](std::string app) {
        files["app"] = std::move(app);
        return pass.translatePackage(ctx, "app", [&](const auto& path) {
            return parser.parse(files.at(path));
        });
    };
    auto error = [&](std::string app) -> std::string {
        try { translate(std::move(app)); }
        catch (const std::invalid_argument& e) {
            std::string message = e.what();
            if (message.starts_with("app: ")) message.erase(0, 5);
            auto prefix = message.find_first_not_of("0123456789: ");
            return message.substr(prefix);
        }
        return {};
    };
    CHECK_EQ(error("import hidden; func main() -> Int { return secret(); }"), "Unknown function: secret");
    CHECK_EQ(error("import hidden; func main() -> Int { return hidden.secret(); }"), "Unknown function: hidden.secret");
    CHECK_EQ(translate("import hidden; func main() -> Int { return @reveal(); }").size(), 2u);
    CHECK_EQ(error("import cycle;"), "Import cycle: app -> cycle -> app");
    CHECK_EQ(error("import bridge; func main() -> Int { return f(); }"), "Unknown function: f");
    CHECK_EQ(error("import bridge; func main() -> Int { return left.f(); }"), "Unknown package: left");
    CHECK_EQ(error("import right; import left; func main() -> Int { return f(); }"),
             "Ambiguous function: f in left and right");
    CHECK_EQ(translate("import left; import right; func main() -> Int { return right.f(); }").size(), 3u);
    CHECK_EQ(translate("import bridge; func main() -> Int { return @get(); }").size(), 3u);
}

TEST_CASE("Directory compilation isolates symbols and single-file compilation skips unrelated files")
{
    using namespace Elite;
    IR::IRContext ctx;
    auto parser = fixtures::compile();
    auto compilePath = [&](const auto& path) {
        return Translater::compileSource(ctx, directory / path, parser);
    };
    auto units = compilePath("units/independent");
    REQUIRE_EQ(units.size(), 2u);
    const auto& first = units.at("test/fixtures/units/independent/first.e")->members.at(0)->symbol;
    const auto& second = units.at("test/fixtures/units/independent/second.e")->members.at(0)->symbol;
    CHECK_EQ(first.name, second.name);
    CHECK(first.owner != second.owner);
    CHECK_EQ(compilePath("units/missing/helper.e").size(), 1u);
    CHECK_THROWS(compilePath("units/missing/main.e"));
    CHECK_THROWS(compilePath("units/missing"));
    CHECK_EQ(compilePath("Power.e").size(), 1u);
    auto imported = compilePath("packages/std/math/api.e");
    REQUIRE_EQ(imported.size(), 2u);
    CHECK(imported.contains("std/math/helpers.e"));
}

TEST_CASE("Generated encoder is called from composed syntax with its computed result type")
{
    using namespace Elite;
    IR::IRContext ctx;
    auto units = Translater::compileSource(ctx, directory / "first_class/encoder.e", fixtures::compile());
    auto& members = units.at("test/fixtures/first_class/encoder.e")->members;
    REQUIRE_EQ(members.size(), 2u);
    auto& main = dynamic_cast<const IR::FunctionDecl&>(*members.front());
    auto& ret = dynamic_cast<const IR::ReturnStmt&>(*main.body->statements.back());
    auto& call = dynamic_cast<const IR::IndirectCallExpr&>(*ret.result);
    auto& ref = dynamic_cast<const IR::FunctionRefExpr&>(call.callee);
    CHECK_EQ(&ref.function, &members.back()->symbol);
    IR::TypeContext types(ctx);
    CHECK_EQ(&call.type, &types.integer(64));
    CHECK_EQ(&call.arguments.at(0)->type, &types.integer(32));
}

TEST_CASE("Direct initialization is distinct from calls and multiplication in the parse forest")
{
    using namespace Elite;
    auto parser = fixtures::compile();
    auto check = [&](std::string_view input, const std::string& expected) {
        auto forest = parser.parseForest(input);
        REQUIRE(forest.accepted());
        CHECK(!forest.ambiguous());
        auto statements = AST::Program(parser.parse(input)).statements();
        REQUIRE_EQ(statements.size(), 1u);
        CHECK_EQ(statements.front().kind(), expected);
    };
    for (auto input : {"wireType(E) name(x);", "Int x(1);", "T x();", "T x(a,b);",
                       "constT x(y);", "deferT x(y);", "*T x(y);", "T(x)y(z);"})
        check(input, AST::DirectInit::kindName());
    for (auto input : {"T(x);", "T (x) (y);", "T*x(y);", "returnValue(x);", "deleteItem(x);"})
        check(input, AST::ExprStmt::kindName());
    check("return f(x);", AST::ReturnStmt::kindName());
    check("defer f(x);", AST::DeferStmt::kindName());
    CHECK_THROWS(parser.parse("T x(1) + 2;"));
}

TEST_CASE("Block imports are inherited from the declaration onward and do not escape")
{
    auto parser = fixtures::compile();
    auto compile = [&](const std::string& app) {
        IR::IRContext ctx;
        Translater::IRTranslate pass;
        const std::map<std::string, std::string> files{
            {"app", app},
            {"left", "func f() -> Int { return 1; } macro get() { return f(); }"},
            {"right", "func f() -> Int { return 2; }"},
            {"loop", "func g() -> Int { import app; return 0; }"}};
        return pass.translatePackage(ctx, "app", [&](const auto& path) {
            return parser.parse(files.at(path));
        }).size();
    };
    CHECK_EQ(compile("func f1() -> Int { import left; import left; { return left.f() + @get(); } }"
                     "func f2() -> Int { import right; return f(); }"), 3u);
    CHECK_EQ(compile("func f1() -> Int { import left; { import right; right.f(); } return f(); }"), 3u);
    CHECK_THROWS(compile("func g() -> Int { f(); import left; return 0; }"));
    CHECK_THROWS(compile("func g() -> Int { { import left; } return left.f(); }"));
    CHECK_THROWS(compile("func g() -> Int { import left; return f(); } func h() -> Int { return f(); }"));
    CHECK_THROWS(compile("func g() -> Int { import left; import right; return f(); }"));
    CHECK_THROWS(compile("func g() -> Int { import loop; return 1; }"));
}

TEST_CASE("Source syntax rules apply only in the importing lexical region")
{
    auto parser = fixtures::compile();
    auto parse = [&](std::string source) {
        return AST::Program(Sdf::parseSource(parser, std::move(source), directory, directory / "scoped/main.e"));
    };
    auto tree = parse("// import Missing; {\nimport MathSyntax;\n"
                      "return twice!(2 ** 3 ** 2);");
    auto result = tree.statements().at(0).as<AST::ReturnStmt>().value().value().as<AST::CallExpr>();
    CHECK_EQ(result.node()->source.line, 3u);
    CHECK_EQ(result.callee().as<AST::Identifier>().name(), "twice");
    auto power = result.arguments().at(0).as<AST::BinaryExpr>();
    CHECK_EQ(power.op(), "**");
    CHECK_EQ(power.right().as<AST::BinaryExpr>().op(), "**");
    CHECK_EQ(parse("{ import Power; { return 2 ** 3; } }").statements().size(), 1u);
    CHECK_EQ(parse("let s = \"import Missing\";").statements().size(), 1u);
    CHECK_THROWS(parse("return 2 ** 3; import Power;"));
    CHECK_THROWS(parse("{ import Power; } return 2 ** 3;"));
    CHECK_THROWS(parse("{ import MathSyntax; } { return twice!(1); }"));
    const std::string declaration = R"(
syntax Local {
    use Elite
    bind ir Pow binary **
    rules
        Expr.Pow = Expr "**" Expr {group Power, right}
}
)";
    auto mixed = parse("let marker = \"syntax Fake {\";" + declaration + "return 2 ** 3;");
    REQUIRE_EQ(mixed.statements().size(), 2u);
    auto expr = mixed.statements().at(1).as<AST::ReturnStmt>().value().value().as<AST::BinaryExpr>();
    CHECK_EQ(expr.op(), "**");
    CHECK_EQ(expr.node()->source.line, 8u);
    CHECK_THROWS(parse("return 2 ** 3;" + declaration));
    CHECK_THROWS(parse("syntax Broken {\nuse Elite\n"));
    CHECK_THROWS(parse(declaration + declaration));
    CHECK_THROWS(parse("import syntax Power; return 0;"));
    CHECK_THROWS(parse("import Power return 1;"));
    CHECK_THROWS(parser.parse("return 2 ** 3;"));
}

TEST_CASE("Lifecycle annotations are local and resolved hooks follow types through a diamond")
{
    using namespace Elite;
    auto parser = fixtures::compile();
    Translater::IRTranslate pass;
    IR::IRContext ctx;
    std::map<std::string, std::string> files{
        {"left", "struct Item {} lifecycle @tag = onScopeExit(exclusive, 0); "
                 "@tag func action(x: Item) -> Void {}"},
        {"right", "struct Item {} lifecycle @tag = onBindingCreated(compose, 0); "
                  "@tag func action(x: Item) -> Void {}"},
        {"bridge", "import left; func make() -> left.Item { return left.Item(); }"}};
    auto compile = [&](std::string app) {
        files["app"] = std::move(app);
        return pass.translatePackage(ctx, "app", [&](const auto& path) {
            return parser.parse(files.at(path));
        });
    };
    files["audit"] = "annotation @log = onEnter(write); @private func write() -> Void {} "
                     "@log func audited() -> Int { return 42; }";
    CHECK_THROWS(compile("import audit; @log func f() -> Void {}"));
    CHECK_EQ(compile("import audit; annotation @log = onExit(done); func done() -> Void {} "
                     "@log func main() -> Int { return audited(); }").size(), 2u);
    CHECK_THROWS(compile("func f() -> Void {} @private"));
    CHECK_THROWS(compile("import left; struct T {} @tag func hijack(x: T) -> Void {}"));
    CHECK_THROWS(compile("import left; lifecycle @tag = onScopeExit(compose, 1); "
                         "@tag func hijack(x: left.Item) -> Void {}"));
    for (auto imports : {"import left; import right; import bridge; ",
                         "import bridge; import right; import left; "}) {
        auto modules = compile(std::string(imports) +
            "func main() -> Int { let a = make(); let b = right.Item(); return 0; }");
        const auto& fn = dynamic_cast<const IR::FunctionDecl&>(*modules.at("app")->members.front());
        const auto& decl = dynamic_cast<const IR::VariableDeclStmt&>(*fn.body->statements.at(1));
        const auto& init = dynamic_cast<const IR::LetExpr&>(*decl.initializer);
        const auto& created = dynamic_cast<const IR::BlockExpr&>(init.body);
        auto callee = [](const IR::Stmt& stmt) {
            auto& call = dynamic_cast<const IR::ExprStmt&>(stmt);
            return &dynamic_cast<const IR::DirectCallExpr&>(call.expression).function;
        };
        CHECK(callee(*created.body.statements.at(0)) == &modules.at("right")->members.back()->symbol);
        const auto& exit = dynamic_cast<const IR::ReturnStmt&>(*fn.body->statements.back());
        REQUIRE_EQ(exit.onExit.size(), 1u);
        CHECK(callee(exit.onExit.back()->action) == &modules.at("left")->members.back()->symbol);
    }
}
