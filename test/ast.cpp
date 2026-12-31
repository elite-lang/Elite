#include "AST/Registry.h"
#include "AstTestSupport.h"
#include <zeroerr.h>
#include <stdexcept>

namespace {
using namespace Elite::AST;

Registry language() {
    Registry r;
    r.category("Elite.Expr");
    r.define({"Elite.Int", {"Elite.Expr"}, {{"value", Type::Integer, {}}}});
    r.category("SQL.Param");
    r.define({"SQL.Bind", {"SQL.Param"}, {{"expr", Type::Child, "Elite.Expr"}}});
    r.define({"SQL.Select", {"Elite.Expr"}, {
        {"columns", Type::Text, {}, Count::OneOrMore},
        {"limit", Type::Child, "SQL.Param", Count::Optional}
    }});
    return r;
}

// Example of the accessors a schema generator could emit.
struct SelectView {
    NodeRef node;
    const Slot& columns() const { return node->get("columns"); }
    NodeRef limit() const {
        const auto& slot = node->get("limit");
        return slot.empty() ? nullptr : slot.front().asChild();
    }
};

TEST_CASE("AST.SpliceAcrossDialects") {
    auto r = language();
    auto n = r.make("Elite.Int", {{Value(10)}});
    auto param = r.make("SQL.Bind", {{Value(n)}});
    SelectView query{r.make("SQL.Select", {{Value("id"), Value("name")}, {}})};
    SelectView updated{r.replace(*query.node, "limit", {Value(param)})};
    CHECK(!query.limit());
    CHECK_EQ(updated.columns()[1].asText(), "name");
    CHECK_EQ(updated.limit()->one("expr").asChild(), n);
    CHECK_EQ(n->one("value").asInteger(), 10);
    CHECK(throwsInvalidArgument([&] { (void)r.replace(*query.node, "limit", {Value(n)}); }));
    CHECK(throwsInvalidArgument([&] { (void)r.replace(*query.node, "limit", {Value(param), Value(param)}); }));
    CHECK(throwsInvalidArgument([&] { (void)r.replace(*query.node, "columns", {}); }));
}

TEST_CASE("AST.InvalidInput") {
    auto r = language();
    CHECK(throwsInvalidArgument([&] { (void)r.define({"Bad", {}, {{"x", Type::Child, "Unknown"}}}); }));
    CHECK(throwsInvalidArgument([&] { (void)r.define({"Elite.Int", {}, {}}); }));
    CHECK(throwsInvalidArgument([&] { (void)r.make("Elite.Int", {}); }));
    CHECK(throwsInvalidArgument([&] { (void)r.make("Elite.Int", {{Value("10")}}); }));
    auto foreign = language().make("Elite.Int", {{Value(10)}});
    CHECK(throwsInvalidArgument([&] { (void)r.make("SQL.Bind", {{Value(foreign)}}); }));
    CHECK(throwsInvalidArgument([&] { (void)r.make("SQL.Bind", {{Value(NodeRef{})}}); }));
}

TEST_CASE("AST.ReferenceNamespace") {
    Registry r;
    r.define({"RTL.Read", {}, {{"wire", Type::Reference, "RTL.Wire"}}});
    auto read = r.make("RTL.Read", {{Value(Reference{"RTL.Wire", 42})}});
    CHECK_EQ(read->one("wire").asReference().id, 42u);
    CHECK(throwsInvalidArgument([&] { (void)r.replace(*read, "wire", {Value(Reference{"SQL.Table", 42})}); }));
}
}
