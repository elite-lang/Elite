#include "EliteGrammar.h"
#include "EliteSource.h"

namespace Elite::Sdf {
void loadElite(Grammar& grammar, AstBindings& bindings)
{
    grammar.loadSource({"Elite.e", eliteSource});
    bindings.constructors["Elite.Expr.IntLiteral"] = {"Elite.IntLiteral", {}, {}, {}, "Elite.WideIntLiteral"};
    bindings.constructors["Elite.Modifier.Intrinsic"] = {"Elite.Identifier", {}, {}, {}, {}, {}, true, "$intrinsic:"};
    bindings.constructors["Elite.Modifier.Assembly"] = {"Elite.Identifier", {}, {}, {}, {}, {}, true, "$asm:"};
    bindings.constructors["Elite.ScalarArg.StringLiteral"] = {"Elite.StringLiteral", {}, {}, {}, {}, {}, true};
    bindings.constructors["Elite.ScalarArg.True"] = {"Elite.BoolLiteral", {{"value", "1"}}};
    bindings.constructors["Elite.ScalarArg.False"] = {"Elite.BoolLiteral", {{"value", "0"}}};
    auto bind = [&](std::string name, std::string kind, std::string op) {
        auto sort = kind == "BinaryExpr" || (kind == "UnaryExpr" && (op == "-" || op == "+" || op == "!" || op == "~"))
            ? "Elite.ScalarArg." : "Elite.Expr.";
        bindings.constructors[sort + name] = {"Elite." + kind, {{"op", op}}};
    };
    bindings.constructors["Elite.Expr.NewExpr"] = {"Elite.NewExpr", {}, {}, {"dimensions"}};
    bindings.constructors["Elite.Expr.NewArray"] = {"Elite.NewExpr", {}, {}, {"arguments"}};
    bindings.constructors["Elite.Expr.EmptyList"] = {"Elite.ListNode", {}, {}, {"items"}};
    bind("Address", "UnaryExpr", "&");
    bind("Deref", "UnaryExpr", "*");
    bind("PreIncrement", "UnaryExpr", "++");
    bind("PreDecrement", "UnaryExpr", "--");
    bind("Increment", "PostfixExpr", "++");
    bind("Decrement", "PostfixExpr", "--");
    bind("Negate", "UnaryExpr", "-");
    bind("Positive", "UnaryExpr", "+");
    bind("Not", "UnaryExpr", "!");
    bind("Complement", "UnaryExpr", "~");
    bind("Multiply", "BinaryExpr", "*");
    bind("Divide", "BinaryExpr", "/");
    bind("Remainder", "BinaryExpr", "%");
    bind("Add", "BinaryExpr", "+");
    bind("Subtract", "BinaryExpr", "-");
    bind("ShiftLeft", "BinaryExpr", "<<");
    bind("ShiftRight", "BinaryExpr", ">>");
    bind("Less", "BinaryExpr", "<");
    bind("LessEqual", "BinaryExpr", "<=");
    bind("Greater", "BinaryExpr", ">");
    bind("GreaterEqual", "BinaryExpr", ">=");
    bind("Equal", "BinaryExpr", "==");
    bind("Different", "BinaryExpr", "!=");
    bind("BitAnd", "BinaryExpr", "&");
    bind("BitXor", "BinaryExpr", "^");
    bind("BitOr", "BinaryExpr", "|");
    bind("And", "BinaryExpr", "&&");
    bind("Or", "BinaryExpr", "||");
    bind("Assign", "AssignExpr", "=");
    bind("AddAssign", "AssignExpr", "+=");
    bind("SubAssign", "AssignExpr", "-=");
    bind("MulAssign", "AssignExpr", "*=");
    bind("DivAssign", "AssignExpr", "/=");
    bind("AndAssign", "AssignExpr", "&=");
    bind("OrAssign", "AssignExpr", "|=");
    bind("XorAssign", "AssignExpr", "^=");
    bind("ShiftLeftAssign", "AssignExpr", "<<=");
    bind("ShiftRightAssign", "AssignExpr", ">>=");
    bind("ModAssign", "AssignExpr", "%=");
    bindings.constructors["Elite.Type.ConstraintList"] = {"Elite.NamedType", {{"name", "Constraint[]"}}};
    bindings.constructors["Elite.UnionFieldBare.VarDecl"] = {"Elite.VarDecl", {}, {}, {"initializer"}};
    bindings.constructors["Elite.Scoped.EnumDeclTrailing"] = {"Elite.EnumDecl", {}};
    bindings.constructors["Elite.Expr.MatchExprTrailing"] = {"Elite.MatchExpr", {}};
    bindings.constructors["Elite.Stmt.MatchStmtTrailing"] = {"Elite.MatchStmt", {}};
    bindings.constructors["Elite.Stmt.ComptimeMatchTrailing"] = {"Elite.ComptimeMatch", {}};
    bindings.constructors["Elite.Stmt.ImportBare"] = {"Elite.ImportDecl", {}};
    bindings.constructors["Elite.Expr.OperatorMember"] = {"Elite.MemberExpr"};
    bindings.constructors["Elite.Stmt.OperatorDecl"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 4, 0}};
    bindings.constructors["Elite.Stmt.VariadicFunction"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 0}, {"body"}};
    bindings.constructors["Elite.Stmt.ExternalFunction"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 0}, {"body"}};
    bindings.constructors["Elite.DomainIntersection.SetDifference"] = {"Elite.ApplyType", {{"name", "AllOf"}}};
    bindings.constructors["Elite.DomainExclusion.Exclude"] = {"Elite.ApplyType", {{"name", "Not"}}};
    bindings.constructors["Elite.DomainUnion.SetUnion"] = {"Elite.ApplyType", {{"name", "AnyOf"}}};
    bindings.constructors["Elite.DomainIntersection.SetIntersection"] = {"Elite.ApplyType", {{"name", "AllOf"}}};
    bindings.constructors["Elite.DomainAtom.SetComplement"] = {"Elite.ApplyType", {{"name", "Not"}}};
    bindings.constructors["Elite.WhereRule.Guarded"] = {"Elite.ApplyType", {{"name", "Type"}}};
    bindings.constructors["Elite.WhereRule.Domain"] = {"Elite.ApplyType", {{"name", "Type"}}};
    bindings.constructors["Elite.WhereParam.LessEqual"] = {"Elite.Identifier"};
    bindings.constructors["Elite.WhereParam.EqualSize"] = {"Elite.Identifier"};
    bindings.constructors["Elite.ContractClause.Disjoint"] = {"Elite.Identifier"};
    bindings.constructors["Elite.ContractClause.EqualSize"] = {"Elite.Identifier"};
    bindings.constructors["Elite.ContractClause.LessEqual"] = {"Elite.Identifier"};
    bindings.constructors["Elite.ContractClause.Initialized"] = {"Elite.Identifier"};
    bindings.constructors["Elite.ContractClause.ResultBound"] = {"Elite.Identifier"};
    bindings.constructors["Elite.WhereParam.Disjoint"] = {"Elite.Identifier"};
    bindings.constructors["Elite.WhereParam.TypeBinding"] = {"Elite.Parameter", {}, {}, {"modifiers", "defaultValue"}};
    bindings.constructors["Elite.Stmt.ContractFunction"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 4, 0}};
    bindings.constructors["Elite.Stmt.WhereFunction"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 4, 0}};
    bindings.constructors["Elite.Stmt.FunctionDecl"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 4, 0}};
}


Grammar::Parser eliteParser()
{
    Grammar grammar;
    AstBindings bindings;
    loadElite(grammar, bindings);
    return grammar.compile("Elite", {}, bindings);
}
}
