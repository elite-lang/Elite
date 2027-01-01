import std.strings;
import compiler.grammar.Validate;
import compiler.ast.Tree;

// Operator spelling is fixed by the Elite production, not a lexical child.
// Keep in sync with loadElite in src/Parser/EliteGrammar.cpp.
@private func operatorNode(args: AstValues, kind: String, op: String) -> String {
    if (kind == "PostfixExpr") { args.push(astText("", op)); }
    else { args.insert(0, astText("", op)); }
    return kind;
}

func bindElite(kind: String, args: AstValues) -> String {
    if (kind == "EmptyList") { return "ListNode"; }
    if (kind == "ImportBare") { return "ImportDecl"; }
    if (kind == "OperatorDecl") { return "FunctionDecl"; }
    if (kind == "ConstraintList") { args.push(astText("", "Constraint[]")); return "NamedType"; }
    if (kind == "EnumDeclTrailing") { return "EnumDecl"; }
    if (kind == "MatchExprTrailing") { return "MatchExpr"; }
    if (kind == "MatchStmtTrailing") { return "MatchStmt"; }
    if (kind == "StringLiteral" && args.size() == 1) {
        let arg = args.getOr(0, astText("", ""));
        let text = view(arg.text);
        let value = stringBuilder();
        let i = 1;
        while (i < text.size() - 1) {
            let part = decodeByte(text, i);
            value.appendByte(part.value);
            i = part.next;
        }
        args.set(0, astText("", value.toString()));
    }
    if (kind == "True" || kind == "False") {
        if (kind == "True") { args.push(astText("", "1")); }
        else { args.push(astText("", "0")); }
        return "BoolLiteral";
    }
    if (kind == "Address") { return operatorNode(args, "UnaryExpr", "&"); }
    if (kind == "Deref") { return operatorNode(args, "UnaryExpr", "*"); }
    if (kind == "PreIncrement") { return operatorNode(args, "UnaryExpr", "++"); }
    if (kind == "PreDecrement") { return operatorNode(args, "UnaryExpr", "--"); }
    if (kind == "Increment") { return operatorNode(args, "PostfixExpr", "++"); }
    if (kind == "Decrement") { return operatorNode(args, "PostfixExpr", "--"); }
    if (kind == "Negate") { return operatorNode(args, "UnaryExpr", "-"); }
    if (kind == "Positive") { return operatorNode(args, "UnaryExpr", "+"); }
    if (kind == "Not") { return operatorNode(args, "UnaryExpr", "!"); }
    if (kind == "Complement") { return operatorNode(args, "UnaryExpr", "~"); }
    if (kind == "Multiply") { return operatorNode(args, "BinaryExpr", "*"); }
    if (kind == "Divide") { return operatorNode(args, "BinaryExpr", "/"); }
    if (kind == "Remainder") { return operatorNode(args, "BinaryExpr", "%"); }
    if (kind == "Add") { return operatorNode(args, "BinaryExpr", "+"); }
    if (kind == "Subtract") { return operatorNode(args, "BinaryExpr", "-"); }
    if (kind == "ShiftLeft") { return operatorNode(args, "BinaryExpr", "<<"); }
    if (kind == "ShiftRight") { return operatorNode(args, "BinaryExpr", ">>"); }
    if (kind == "Less") { return operatorNode(args, "BinaryExpr", "<"); }
    if (kind == "LessEqual") { return operatorNode(args, "BinaryExpr", "<="); }
    if (kind == "Greater") { return operatorNode(args, "BinaryExpr", ">"); }
    if (kind == "GreaterEqual") { return operatorNode(args, "BinaryExpr", ">="); }
    if (kind == "Equal") { return operatorNode(args, "BinaryExpr", "=="); }
    if (kind == "Different") { return operatorNode(args, "BinaryExpr", "!="); }
    if (kind == "BitAnd") { return operatorNode(args, "BinaryExpr", "&"); }
    if (kind == "BitXor") { return operatorNode(args, "BinaryExpr", "^"); }
    if (kind == "BitOr") { return operatorNode(args, "BinaryExpr", "|"); }
    if (kind == "And") { return operatorNode(args, "BinaryExpr", "&&"); }
    if (kind == "Or") { return operatorNode(args, "BinaryExpr", "||"); }
    if (kind == "Assign") { return operatorNode(args, "AssignExpr", "="); }
    if (kind == "AddAssign") { return operatorNode(args, "AssignExpr", "+="); }
    if (kind == "SubAssign") { return operatorNode(args, "AssignExpr", "-="); }
    if (kind == "MulAssign") { return operatorNode(args, "AssignExpr", "*="); }
    if (kind == "DivAssign") { return operatorNode(args, "AssignExpr", "/="); }
    if (kind == "AndAssign") { return operatorNode(args, "AssignExpr", "&="); }
    if (kind == "OrAssign") { return operatorNode(args, "AssignExpr", "|="); }
    if (kind == "XorAssign") { return operatorNode(args, "AssignExpr", "^="); }
    if (kind == "ShiftLeftAssign") { return operatorNode(args, "AssignExpr", "<<="); }
    if (kind == "ShiftRightAssign") { return operatorNode(args, "AssignExpr", ">>="); }
    if (kind == "ModAssign") { return operatorNode(args, "AssignExpr", "%="); }
    return kind;
}

// Stage 0 stores the return type before the parameters and modifiers last.
func functionFields(tree: AstTree, args: AstValues) -> AstValues {
    let ordered = makeAstValues();
    let empty = astText("", "");
    let name = -1;
    let result = -1;
    for (let i = 0; i < args.size(); i++) {
        let item = args.getOr(i, empty);
        let node = astNode(tree, item.child);
        if (node.kind == "Identifier") { name = i; }
        if (node.category == "TypeExpr") { result = i; }
    }
    if (name < 0 || result <= name) { return args; }
    ordered.push(args.getOr(name, empty));
    ordered.push(args.getOr(result, empty));
    for (let i = name + 1; i < result; i++) { ordered.push(args.getOr(i, empty)); }
    for (let i = result + 1; i < args.size(); i++) { ordered.push(args.getOr(i, empty)); }
    for (let i = 0; i < name; i++) { ordered.push(args.getOr(i, empty)); }
    return ordered;
}
