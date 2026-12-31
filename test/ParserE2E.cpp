#include "AST/EliteNodes.h"
#include "Parser/Sdf.h"
#include <zeroerr.h>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <stdexcept>

namespace {
using namespace Elite;
const std::filesystem::path fixtures(ELITE_FIXTURES);

std::string source(const char* name)
{
    std::ifstream file(fixtures / name, std::ios::binary);
    if (!file)
        throw std::runtime_error(std::string("missing fixture: ") + name);
    return std::string(std::istreambuf_iterator<char>(file), {});
}

Sdf::Grammar::Parser compile(bool power = false)
{
    Sdf::Grammar grammar;
    auto root = grammar.loadFile(fixtures / "Elite.sdf3");
    Sdf::AstBindings bindings;
    bindings.constructors["Elite.Expr.Add"] = {"Elite.BinaryExpr", {{"op", "+"}}};
    bindings.constructors["Elite.Expr.Multiply"] = {"Elite.BinaryExpr", {{"op", "*"}}};
    if (power) {
        root = grammar.loadFile(fixtures / "Power.sdf3");
        bindings.constructors["Elite.Expr.Pow"] = {"Elite.BinaryExpr", {{"op", "**"}}};
    }
    return grammar.compile(root, {}, bindings);
}

TEST_CASE("Files to AST: statement lists, optional values and call arguments")
{
    AST::Program program(compile().parse(source("program.el")));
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
    auto input = source("power.el");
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
    auto input = source("missing-close.el");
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
