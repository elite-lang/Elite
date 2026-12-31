#include "EliteGrammar.h"
#include "EliteSource.h"

namespace Elite::Sdf {
void loadElite(Grammar& grammar, AstBindings& bindings)
{
    grammar.loadSource({"Elite.sdf3", eliteSource});
    bindings.constructors["Elite.Expr.IntLiteral"] = {"Elite.IntLiteral", {}, {}, {}, "Elite.WideIntLiteral"};
    bindings.constructors["Elite.Expr.StringLiteral"] = {"Elite.StringLiteral", {}, {}, {}, {}, {}, true};
    auto bind = [&](std::string name, std::string kind, std::string op) {
        bindings.constructors["Elite.Expr." + name] = {"Elite." + kind, {{"op", op}}};
    };
    bindings.constructors["Elite.Expr.NewExpr"] = {"Elite.NewExpr", {}, {}, {"dimensions"}};
    bindings.constructors["Elite.Expr.NewArray"] = {"Elite.NewExpr", {}, {}, {"arguments"}};
    bindings.constructors["Elite.Expr.EmptyList"] = {"Elite.ListNode", {}, {}, {"items"}};
    bind("Address", "UnaryExpr", "&");
    bind("Deref", "UnaryExpr", "*");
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
    bind("ModAssign", "AssignExpr", "%=");
    bindings.constructors["Elite.Stmt.EnumDeclTrailing"] = {"Elite.EnumDecl", {}};
    bindings.constructors["Elite.Expr.MatchExprTrailing"] = {"Elite.MatchExpr", {}};
    bindings.constructors["Elite.Stmt.MatchStmtTrailing"] = {"Elite.MatchStmt", {}};
    bindings.constructors["Elite.Stmt.ImportBare"] = {"Elite.ImportDecl", {}};
    bindings.constructors["Elite.Expr.True"] = {"Elite.BoolLiteral", {{"value", "1"}}};
    bindings.constructors["Elite.Expr.False"] = {"Elite.BoolLiteral", {{"value", "0"}}};
    bindings.constructors["Elite.Expr.OperatorMember"] = {"Elite.MemberExpr"};
    bindings.constructors["Elite.Stmt.OperatorDecl"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 4, 0}};
    bindings.constructors["Elite.Stmt.VariadicFunction"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 0}, {"body"}};
    bindings.constructors["Elite.Stmt.ExternalFunction"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 0}, {"body"}};
    bindings.constructors["Elite.Stmt.FunctionDecl"] = {"Elite.FunctionDecl", {}, {1, 3, 2, 4, 0}};
}

Grammar::Parser ownershipParser()
{
    Grammar grammar;
    AstBindings bindings;
    loadElite(grammar, bindings);
    grammar.loadSource({"Ownership.sdf3", ownershipSource});
    auto& rules = bindings.constructors;
    rules["Ownership.Place.Field"] = {"Elite.MemberExpr"};
    rules["Ownership.Place.Element"] = {"Elite.IndexExpr"};
    rules["Elite.Type.SharedRef"] = {"Elite.RefType", {{"mode", "ref"}}};
    rules["Elite.Type.MutableRef"] = {"Elite.RefType", {{"mode", "mut ref"}}};
    rules["Elite.Expr.Borrow"] = {"Elite.UnaryExpr", {{"op", "ref"}}};
    rules["Elite.Expr.BorrowMut"] = {"Elite.UnaryExpr", {{"op", "mut ref"}}};
    rules["Elite.Stmt.MoveDecl"] = {"Elite.MoveDecl"};
    rules["Elite.Stmt.Move"] = {"Elite.MoveStmt"};
    return grammar.compile("Ownership", {}, bindings);
}

Grammar::Parser eliteParser()
{
    Grammar grammar;
    AstBindings bindings;
    loadElite(grammar, bindings);
    return grammar.compile("Elite", {}, bindings);
}
}
