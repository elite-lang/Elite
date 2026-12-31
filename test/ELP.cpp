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
    std::ofstream("bad-version.elp", std::ios::binary).write("ELP\x1a\x02\0\0\0", 8);
    CHECK_THROWS(ELP::Package::open("bad-version.elp"));
    std::filesystem::remove("bad-version.elp");
}
