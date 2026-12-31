#include "AST/Registry.h"
#include <gtest/gtest.h>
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

TEST(AST, SpliceAcrossDialects) {
    auto r = language();
    auto n = r.make("Elite.Int", {{Value(10)}});
    auto param = r.make("SQL.Bind", {{Value(n)}});
    SelectView query{r.make("SQL.Select", {{Value("id"), Value("name")}, {}})};
    SelectView updated{r.replace(*query.node, "limit", {Value(param)})};
    EXPECT_FALSE(query.limit());
    EXPECT_EQ(updated.columns()[1].asText(), "name");
    EXPECT_EQ(updated.limit()->one("expr").asChild(), n);
    EXPECT_EQ(n->one("value").asInteger(), 10);
    EXPECT_THROW(r.replace(*query.node, "limit", {Value(n)}), std::invalid_argument);
    EXPECT_THROW(r.replace(*query.node, "limit", {Value(param), Value(param)}),
                 std::invalid_argument);
    EXPECT_THROW(r.replace(*query.node, "columns", {}), std::invalid_argument);
}

TEST(AST, InvalidInput) {
    auto r = language();
    EXPECT_THROW(r.define({"Bad", {}, {{"x", Type::Child, "Unknown"}}}), std::invalid_argument);
    EXPECT_THROW(r.define({"Elite.Int", {}, {}}), std::invalid_argument);
    EXPECT_THROW(r.make("Elite.Int", {}), std::invalid_argument);
    EXPECT_THROW(r.make("Elite.Int", {{Value("10")}}), std::invalid_argument);
    auto foreign = language().make("Elite.Int", {{Value(10)}});
    EXPECT_THROW(r.make("SQL.Bind", {{Value(foreign)}}), std::invalid_argument);
    EXPECT_THROW(r.make("SQL.Bind", {{Value(NodeRef{})}}), std::invalid_argument);
}

TEST(AST, ReferenceNamespace) {
    Registry r;
    r.define({"RTL.Read", {}, {{"wire", Type::Reference, "RTL.Wire"}}});
    auto read = r.make("RTL.Read", {{Value(Reference{"RTL.Wire", 42})}});
    EXPECT_EQ(read->one("wire").asReference().id, 42u);
    EXPECT_THROW(r.replace(*read, "wire", {Value(Reference{"SQL.Table", 42})}),
                 std::invalid_argument);
}
}
