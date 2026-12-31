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

TEST_CASE("Ownership: mutable argument addresses the caller's local")
{
    IR::IRContext ctx;
    auto app = directory.parent_path().parent_path() / "packages/ownership_example";
    auto modules = Translater::compileSource(ctx, app, compile());
    const auto& members = modules.at("ownership_example/main.e")->members;
    const auto& bump = dynamic_cast<const IR::FunctionDecl&>(*members.at(0));
    const auto& main = dynamic_cast<const IR::FunctionDecl&>(*members.at(2));
    const auto& statements = main.body->statements;
    const auto& count = dynamic_cast<const IR::VariableDeclStmt&>(*statements.at(0));
    const auto& invoke = dynamic_cast<const IR::ExprStmt&>(*statements.at(3));
    const auto& call = dynamic_cast<const IR::DirectCallExpr&>(invoke.expression);
    CHECK(&call.function == &bump.function);
    const auto& address = dynamic_cast<const IR::AddressOfExpr&>(*call.arguments.at(0));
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
    auto app = directory.parent_path().parent_path() / "packages/ownership_interop/main.e";
    auto modules = Translater::compileSource(ctx, app, compile());
    auto first = [&](const char* path) -> const IR::FunctionDecl& {
        return dynamic_cast<const IR::FunctionDecl&>(*modules.at(path)->members.at(0));
    };
    const auto& main = first("ownership_interop/main.e");
    const auto& bump = first("ownership_interop/counters.e");
    const auto& increment = first("ownership_interop/legacy.e");
    const auto& count = dynamic_cast<const IR::VariableDeclStmt&>(*main.body->statements.at(0));
    const auto& stmt = dynamic_cast<const IR::ExprStmt&>(*main.body->statements.at(1));
    const auto& call = dynamic_cast<const IR::DirectCallExpr&>(stmt.expression);
    CHECK(&call.function == &bump.function);
    const auto& arg = dynamic_cast<const IR::AddressOfExpr&>(*call.arguments.at(0));
    CHECK(&dynamic_cast<const IR::LocalRefExpr&>(arg.place).variable == &count.variable);

    const auto& ret = dynamic_cast<const IR::ReturnStmt&>(*bump.body->statements.at(0));
    const auto& forward = dynamic_cast<const IR::DirectCallExpr&>(*ret.result);
    CHECK(&forward.function == &increment.function);
    const auto& address = dynamic_cast<const IR::AddressOfExpr&>(*forward.arguments.at(0));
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
    auto input = source("power.e");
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
        {"hidden", "func secret() -> Int { return 4; } @private macro reveal() { return secret(); }"},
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
    const auto& first = units.at("independent/first.e")->members.at(0)->symbol;
    const auto& second = units.at("independent/second.e")->members.at(0)->symbol;
    CHECK_EQ(first.name, second.name);
    CHECK(first.owner != second.owner);
    CHECK_EQ(compilePath("units/missing/helper.e").size(), 1u);
    CHECK_THROWS(compilePath("units/missing/main.e"));
    CHECK_THROWS(compilePath("units/missing"));
    CHECK_THROWS(compilePath("Power.sdf3"));
    auto imported = compilePath("packages/std/math/api.e");
    REQUIRE_EQ(imported.size(), 2u);
    CHECK(imported.contains("math/helpers.e"));
}

TEST_CASE("Generated encoder is called from composed syntax with its computed result type")
{
    using namespace Elite;
    IR::IRContext ctx;
    auto units = Translater::compileSource(ctx, directory / "first_class/encoder.e", fixtures::compile());
    auto& members = units.at("first_class/encoder.e")->members;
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
