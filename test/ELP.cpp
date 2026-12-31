#include "Elite/IR/Binary.h"
#include "Parser/EliteGrammar.h"
#include "Translater/SourcePackages.h"
#include "Elite/ELP/Package.h"
#include "AST/EliteNodes.h"
#include <zeroerr.h>
#include <fstream>

using namespace Elite;

TEST_CASE("ELP.OptionalAndRequiredRecords") {
    ELP::Package package;
    package.add("example/data", {7, false, std::string("a\0b", 3)});
    CHECK_THROWS((package.add("example/data", {1, true, {}}), true));
    package.checkCompatibility();
    package.save("optional.elp");
    auto copy = ELP::Package::open("optional.elp");
    CHECK_EQ(copy.records().at("example/data").bytes.size(), 3u);
    CHECK_EQ(copy.records().at("example/data").version, 7u);
    copy.add("example/check", {2, true, {}});
    CHECK_THROWS((copy.checkCompatibility(), true));
    std::filesystem::remove("optional.elp");
}

TEST_CASE("ELP.InvalidRecords") {
    ELP::Package package;
    package.add("ast/main.e", {2, true, {}});
    CHECK_THROWS((package.checkCompatibility(), true));
    AST::Registry registry;
    AST::registerEliteNodes(registry);
    ELP::Package original;
    original.addUnit("a.e", *AST::IntLiteral(registry, -42).node());
    CHECK_EQ(AST::IntLiteral(original.unit("a.e", registry)).value(), -42);
    auto data = original.records().at("ast/a.e").bytes;
    data.pop_back();
    ELP::Package truncated;
    truncated.add("ast/a.e", {1, true, data});
    CHECK_THROWS(truncated.unit("a.e", registry));
    CHECK_THROWS((original.addUnit("../bad.e", *AST::IntLiteral(registry, 1).node()), true));
    std::ofstream("bad-version.elp", std::ios::binary).write("ELP\x1a\x03\0\0\0", 8);
    CHECK_THROWS(ELP::Package::open("bad-version.elp"));
    std::filesystem::remove("bad-version.elp");
}

TEST_CASE("ELP.TypedGraphRoundTrip") {
    using namespace Elite::IR;
    IRContext source;
    IRBuilder b(source);
    auto& m = source.create<ModuleSymbol>({}, "original");
    auto& i = b.types.integer(32);
    auto& f = source.create<FunctionSymbol>({}, "answer", b.types.function({}, i), &m);
    auto& value = b.integer(i, 21);
    auto& sum = b.binary(BinaryOp::Add, value, value);
    auto& ret = source.create<ReturnStmt>({}, f, &sum);
    auto& body = source.create<BlockStmt>({}, Statements{&ret});
    auto& decl = source.create<FunctionDecl>({}, f, Parameters{}, &body);
    auto& module = source.create<Module>({}, m, Declarations{&decl});
    auto bytes = Binary::encode({&module, {}, {{"answer", &f, true, false, {}}}, {}});
    IRContext target;
    auto& owner = target.create<ModuleSymbol>({}, "relocated");
    auto image = Binary::decode(bytes, target, owner);
    auto& restored = dynamic_cast<const FunctionDecl&>(*image.runtime->members.at(0));
    auto& statement = dynamic_cast<const ReturnStmt&>(*restored.body->statements.at(0));
    auto& expression = dynamic_cast<const BinaryExpr&>(*statement.result);
    CHECK_EQ(&statement.target, &restored.function);
    CHECK_EQ(restored.function.owner, &owner);
    CHECK_EQ(image.bindings.at(0).symbol, &restored.function);
    CHECK_EQ(&expression.left, &expression.right);
    CHECK_EQ(&expression.type, &TypeContext(target).integer(32));
    CHECK_EQ(Binary::encode(image), bytes);
    CHECK_THROWS(Binary::decode(bytes + "!", target, owner));
    bytes.pop_back();
    CHECK_THROWS(Binary::decode(bytes, target, owner));
    CHECK_THROWS(Binary::decode("junk", target, owner));
}

TEST_CASE("ELP.MixedSyntaxRetainsOnlyMacro") {
    ELP::Package package;
    IR::IRContext context;
    auto parser = Sdf::eliteParser();
    Translater::compileSource(context, ELP_MIXED, parser, &package);
    auto tree = AST::Program(package.unit("mixed.e", parser.astRegistry()));
    CHECK_EQ(tree.statements().size(), 1u);
    CHECK(tree.statements().front().is<AST::MacroDecl>());
    IR::IRContext target;
    auto& owner = target.create<IR::ModuleSymbol>({}, "mixed");
    auto image = IR::Binary::decode(package.ir("mixed.e"), target, owner);
    CHECK_EQ(image.compileTime.size(), 1u);
    CHECK_EQ(image.compileTime.front()->function.name, "compileValue");
    CHECK_EQ(image.runtime->members.size(), 2u);
}
