import compiler.ast.Schema;
import compiler.parser.grammar.Lower;
import compiler.parser.grammar.Link;
import compiler.parser.grammar.Reader;
import std.strings;

// order indexes grammar slots after constant and omitted fields are removed.
struct Binding {
    let kind: String;
    let field: String;
    let value: String;
    let omit: String;
    let order: String;
    let callee: String;
}
specialize BindingMap = std.Map(String, Binding);
specialize RuleLocations = std.Map(String, String);
struct Bindings { let actions: BindingMap; let locations: RuleLocations; }

func makeBindings() -> Bindings { return Bindings(makeBindingMap(), makeRuleLocations()); }

func bindKind(kind: String, field: String = "", value: String = "", omit: String = "",
              order: String = "", callee: String = "") -> Binding {
    return Binding(kind, field, value, omit, order, callee);
}

func builtinBindings() -> Bindings {
    let b = makeBindingMap();
    b.put("Elite.Expr.Address", bindKind("UnaryExpr", "op", "&"));
    b.put("Elite.Expr.Deref", bindKind("UnaryExpr", "op", "*"));
    b.put("Elite.Expr.PreIncrement", bindKind("UnaryExpr", "op", "++"));
    b.put("Elite.Expr.PreDecrement", bindKind("UnaryExpr", "op", "--"));
    b.put("Elite.Expr.Increment", bindKind("PostfixExpr", "op", "++"));
    b.put("Elite.Expr.Decrement", bindKind("PostfixExpr", "op", "--"));
    b.put("Elite.ScalarArg.Negate", bindKind("UnaryExpr", "op", "-"));
    b.put("Elite.ScalarArg.Positive", bindKind("UnaryExpr", "op", "+"));
    b.put("Elite.ScalarArg.Not", bindKind("UnaryExpr", "op", "!"));
    b.put("Elite.ScalarArg.Complement", bindKind("UnaryExpr", "op", "~"));
    b.put("Elite.ScalarArg.Multiply", bindKind("BinaryExpr", "op", "*"));
    b.put("Elite.ScalarArg.Divide", bindKind("BinaryExpr", "op", "/"));
    b.put("Elite.ScalarArg.Remainder", bindKind("BinaryExpr", "op", "%"));
    b.put("Elite.ScalarArg.Add", bindKind("BinaryExpr", "op", "+"));
    b.put("Elite.ScalarArg.Subtract", bindKind("BinaryExpr", "op", "-"));
    b.put("Elite.ScalarArg.ShiftLeft", bindKind("BinaryExpr", "op", "<<"));
    b.put("Elite.ScalarArg.ShiftRight", bindKind("BinaryExpr", "op", ">>"));
    b.put("Elite.ScalarArg.Less", bindKind("BinaryExpr", "op", "<"));
    b.put("Elite.ScalarArg.LessEqual", bindKind("BinaryExpr", "op", "<="));
    b.put("Elite.ScalarArg.Greater", bindKind("BinaryExpr", "op", ">"));
    b.put("Elite.ScalarArg.GreaterEqual", bindKind("BinaryExpr", "op", ">="));
    b.put("Elite.ScalarArg.Equal", bindKind("BinaryExpr", "op", "=="));
    b.put("Elite.ScalarArg.Different", bindKind("BinaryExpr", "op", "!="));
    b.put("Elite.ScalarArg.BitAnd", bindKind("BinaryExpr", "op", "&"));
    b.put("Elite.ScalarArg.BitXor", bindKind("BinaryExpr", "op", "^"));
    b.put("Elite.ScalarArg.BitOr", bindKind("BinaryExpr", "op", "|"));
    b.put("Elite.ScalarArg.And", bindKind("BinaryExpr", "op", "&&"));
    b.put("Elite.ScalarArg.Or", bindKind("BinaryExpr", "op", "||"));
    b.put("Elite.Expr.Assign", bindKind("AssignExpr", "op", "="));
    b.put("Elite.Expr.AddAssign", bindKind("AssignExpr", "op", "+="));
    b.put("Elite.Expr.SubAssign", bindKind("AssignExpr", "op", "-="));
    b.put("Elite.Expr.MulAssign", bindKind("AssignExpr", "op", "*="));
    b.put("Elite.Expr.DivAssign", bindKind("AssignExpr", "op", "/="));
    b.put("Elite.Expr.AndAssign", bindKind("AssignExpr", "op", "&="));
    b.put("Elite.Expr.OrAssign", bindKind("AssignExpr", "op", "|="));
    b.put("Elite.Expr.XorAssign", bindKind("AssignExpr", "op", "^="));
    b.put("Elite.Expr.ShiftLeftAssign", bindKind("AssignExpr", "op", "<<="));
    b.put("Elite.Expr.ShiftRightAssign", bindKind("AssignExpr", "op", ">>="));
    b.put("Elite.Expr.ModAssign", bindKind("AssignExpr", "op", "%="));
    b.put("Elite.Expr.NewExpr", bindKind("NewExpr", "", "", "dimensions"));
    b.put("Elite.Expr.NewArray", bindKind("NewExpr", "", "", "arguments"));
    b.put("Elite.Expr.EmptyList", bindKind("ListNode", "", "", "items"));
    b.put("Elite.Type.ConstraintList", bindKind("NamedType", "name", "Constraint[]"));
    b.put("Elite.UnionFieldBare.VarDecl", bindKind("VarDecl", "", "", "initializer"));
    b.put("Elite.Scoped.EnumDeclTrailing", bindKind("EnumDecl"));
    b.put("Elite.Expr.MatchExprTrailing", bindKind("MatchExpr"));
    b.put("Elite.Stmt.MatchStmtTrailing", bindKind("MatchStmt"));
    b.put("Elite.Stmt.ImportBare", bindKind("ImportDecl"));
    b.put("Elite.ScalarArg.True", bindKind("BoolLiteral", "value", "1"));
    b.put("Elite.ScalarArg.False", bindKind("BoolLiteral", "value", "0"));
    b.put("Elite.Expr.OperatorMember", bindKind("MemberExpr"));
    b.put("Elite.Stmt.OperatorDecl", bindKind("FunctionDecl", "", "", "", "13240"));
    b.put("Elite.Stmt.FunctionDecl", bindKind("FunctionDecl", "", "", "", "13240"));
    b.put("Elite.Stmt.ExternalFunction", bindKind("FunctionDecl", "", "", "body", "1320"));
    b.put("Elite.Stmt.VariadicFunction", bindKind("FunctionDecl", "", "", "body", "1320"));
    b.put("library.variant:Elite.Stmt.VariantDecl", bindKind("VariantDecl"));
    b.put("library.variant:Elite.Stmt.VariantTrailing", bindKind("VariantDecl"));
    b.put("library.variant:library.variant.Alternative.VariantCase", bindKind("VariantCase"));
    b.put("library.oo:Elite.Stmt.OOClassDecl", bindKind("OOClassDecl"));
    b.put("library.oo:Elite.Stmt.OOInterfaceDecl", bindKind("OOInterfaceDecl"));
    return Bindings(b, makeRuleLocations());
}

func bindingFor(bindings: Bindings, r: SdfRule) -> Binding {
    let b = bindings.actions;
    let key = r.sort + "." + r.ctor;
    let local = r.loc.moduleName + ":" + key;
    if (b.contains(local)) { return b.getOr(local, bindKind("")); }
    if (b.contains(key)) { return b.getOr(key, bindKind("")); }
    if (r.loc.moduleName == "Elite" && astSchema(r.ctor) != "") { return bindKind(r.ctor); }
    return bindKind(key);
}
