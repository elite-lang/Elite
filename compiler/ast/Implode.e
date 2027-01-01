import compiler.ast.Tree;
import compiler.ast.Schema;
import compiler.parser.Sglr;
import std.strings;

// Bind special Elite constructors following src/Parser/EliteGrammar.cpp.
struct Action { let kind: String; let op: String; }
@private func action(name: String) -> Action {
    if (name == "Pow") { return Action("BinaryExpr", "**"); }
    if (name == "Address") { return Action("UnaryExpr", "&"); }
    if (name == "Deref") { return Action("UnaryExpr", "*"); }
    if (name == "PreIncrement") { return Action("UnaryExpr", "++"); }
    if (name == "PreDecrement") { return Action("UnaryExpr", "--"); }
    if (name == "Increment") { return Action("PostfixExpr", "++"); }
    if (name == "Decrement") { return Action("PostfixExpr", "--"); }
    if (name == "Negate") { return Action("UnaryExpr", "-"); }
    if (name == "Positive") { return Action("UnaryExpr", "+"); }
    if (name == "Not") { return Action("UnaryExpr", "!"); }
    if (name == "Complement") { return Action("UnaryExpr", "~"); }
    if (name == "Multiply") { return Action("BinaryExpr", "*"); }
    if (name == "Divide") { return Action("BinaryExpr", "/"); }
    if (name == "Remainder") { return Action("BinaryExpr", "%"); }
    if (name == "Add") { return Action("BinaryExpr", "+"); }
    if (name == "Subtract") { return Action("BinaryExpr", "-"); }
    if (name == "ShiftLeft") { return Action("BinaryExpr", "<<"); }
    if (name == "ShiftRight") { return Action("BinaryExpr", ">>"); }
    if (name == "Less") { return Action("BinaryExpr", "<"); }
    if (name == "LessEqual") { return Action("BinaryExpr", "<="); }
    if (name == "Greater") { return Action("BinaryExpr", ">"); }
    if (name == "GreaterEqual") { return Action("BinaryExpr", ">="); }
    if (name == "Equal") { return Action("BinaryExpr", "=="); }
    if (name == "Different") { return Action("BinaryExpr", "!="); }
    if (name == "BitAnd") { return Action("BinaryExpr", "&"); }
    if (name == "BitXor") { return Action("BinaryExpr", "^"); }
    if (name == "BitOr") { return Action("BinaryExpr", "|"); }
    if (name == "And") { return Action("BinaryExpr", "&&"); }
    if (name == "Or") { return Action("BinaryExpr", "||"); }
    if (name == "Assign") { return Action("AssignExpr", "="); }
    if (name == "AddAssign") { return Action("AssignExpr", "+="); }
    if (name == "SubAssign") { return Action("AssignExpr", "-="); }
    if (name == "MulAssign") { return Action("AssignExpr", "*="); }
    if (name == "DivAssign") { return Action("AssignExpr", "/="); }
    if (name == "AndAssign") { return Action("AssignExpr", "&="); }
    if (name == "OrAssign") { return Action("AssignExpr", "|="); }
    if (name == "XorAssign") { return Action("AssignExpr", "^="); }
    if (name == "ShiftLeftAssign") { return Action("AssignExpr", "<<="); }
    if (name == "ShiftRightAssign") { return Action("AssignExpr", ">>="); }
    if (name == "ModAssign") { return Action("AssignExpr", "%="); }
    if (name == "ImportBare") { return Action("ImportDecl", ""); }
    if (name == "OperatorMember") { return Action("MemberExpr", ""); }
    if (name == "OperatorDecl" || name == "ExternalFunction" || name == "VariadicFunction") {
        return Action("FunctionDecl", "");
    }
    if (name == "True" || name == "False") { return Action("BoolLiteral", ""); }
    if (name == "EmptyList") { return Action("ListNode", ""); }
    if (name == "NewArray") { return Action("NewExpr", ""); }
    if (name == "ConstraintList") { return Action("NamedType", ""); }
    if (endsWith(name, "Trailing")) { return Action(name[0:len(name) - 8], ""); }
    return Action(name, "");
}

struct Forest {
    let fileId: Int;
    let tree: AstTree;
    let table: ParseTable;
    let graph: StackGraph;
    let source: StringView;
}
struct Slots { let starts: AstIds; let parts: AstValues; }

@private func unquote(token: String) -> String {
    let out = stringBuilder();
    for (let i = 1; i < len(token) - 1; i++) {
        let c = Int(token[i]);
        if (c == 92) {
            i++;
            c = Int(token[i]);
            if (c == 110) { c = 10; }
            if (c == 116) { c = 9; }
            if (c == 114) { c = 13; }
        }
        out.appendByte(c);
    }
    return out.toString();
}

@private func slotFor(kind: String, field: String, index: Int) -> Int {
    if (kind == "FunctionDecl") {
        if (field == "name") { return 1; }
        if (field == "parameters") { return 2; }
        if (field == "result") { return 3; }
        if (field == "body") { return 4; }
        return 0;
    }
    return index;
}

// Type-only records retain their inference parameters. Value parameters
// lower to an ordinary type factory, just as in the Stage 0 imploder.
@private func recordDeclaration(tree: AstTree, span: AstSpan, slots: Slots) -> AstResult {
    if (slots.starts.size() != 3) { return AstResult(0, "expected record name, parameters and body"); }
    let fields = makeAstValues();
    let name = slots.parts.getOr(0, astChild("", 0)).child;
    fields.push(astChild("name", name));
    let end = slots.starts.getOr(2, -1);
    let body = slots.parts.getOr(end, astChild("", 0)).child;
    let factory = false;
    for (let i = 1; i < end; i++) {
        let id = slots.parts.getOr(i, astChild("", 0)).child;
        let t = astGet(tree, id, "type").child;
        if (astGet(tree, id, "modifiers").child != 0 || astGet(tree, id, "defaultValue").child != 0 ||
            astNode(tree, t).kind != "NamedType") { return AstResult(0, "Expected a Type or scalar record parameter"); }
        let typeName = astGet(tree, t, "name").text;
        if (typeName != "Type") {
            if (typeName != "Int" && typeName != "Bool" && typeName != "String") {
                return AstResult(0, "Unsupported record parameter: " + typeName);
            }
            factory = true;
        }
    }
    if (!factory) {
        for (let i = 1; i < end; i++) {
            let id = slots.parts.getOr(i, astChild("", 0)).child;
            fields.push(astChild("parameters", astGet(tree, id, "name").child));
        }
        fields.push(astChild("body", body));
        return astMake(tree, "GenericStructDecl", span, fields);
    }
    let result = makeAstValues();
    result.push(astText("name", "Type"));
    fields.push(astChild("result", astMake(tree, "NamedType", span, result).id));
    for (let i = 1; i < end; i++) {
        fields.push(astChild("parameters", slots.parts.getOr(i, astChild("", 0)).child));
    }
    let data = makeAstValues();
    data.push(astText("name", "$data"));
    let local = astMake(tree, "Identifier", span, data).id;
    let record = makeAstValues();
    record.push(astChild("name", local));
    record.push(astChild("body", body));
    let ret = makeAstValues();
    ret.push(astChild("value", local));
    let block = makeAstValues();
    block.push(astChild("statements", astMake(tree, "StructDecl", span, record).id));
    block.push(astChild("statements", astMake(tree, "ReturnStmt", span, ret).id));
    fields.push(astChild("body", astMake(tree, "Block", span, block).id));
    return astMake(tree, "FunctionDecl", span, fields);
}

@private func construct(tree: AstTree, key: String, span: AstSpan, slots: Slots) -> AstResult {
    let name = key[find(view(key), ".") + 1:len(key)];
    if (name == "GenericStructDecl") { return recordDeclaration(tree, span, slots); }
    let binding = action(name);
    let kind = binding.kind;
    let fields = makeAstValues();
    let schema = view(astSchema(kind));
    let pos = schema.find("|") + 1;
    let next = 0;
    while (pos < schema.size()) {
        let spec = astRule(schema, pos);
        pos = spec.next;
        let field = spec.field;
        if (field == "op" && binding.op != "") { fields.push(astText(field, binding.op)); continue; }
        if (kind == "BoolLiteral") {
            let bit = 0;
            if (name == "True") { bit = 1; }
            fields.push(astInteger(field, Int64(bit)));
            continue;
        }
        if (name == "ConstraintList") { fields.push(astText(field, "Constraint[]")); continue; }
        if ((name == "NewExpr" && field == "dimensions") || (name == "NewArray" && field == "arguments")
            || name == "EmptyList" || (key == "UnionFieldBare.VarDecl" && field == "initializer")
            || ((name == "ExternalFunction" || name == "VariadicFunction") && field == "body")) { continue; }
        let slot = slotFor(kind, field, next);
        next++;
        let start = slots.starts.getOr(slot, -1);
        if (start < 0) { return AstResult(0, key + ": missing slot for " + field); }
        let stop = slots.starts.getOr(slot + 1, slots.parts.size());
        for (let j = start; j < stop; j++) {
            let part = slots.parts.getOr(j, astText("", ""));
            if (part.child > 0) { fields.push(astChild(field, part.child)); }
            else if (spec.target == "Integer") {
                let value = UInt64(0);
                for (let k = 0; k < len(part.text); k++) {
                    let digit = UInt64(Int(part.text[k]) - 48);
                    if (value > (~UInt64(0) - digit) / UInt64(10)) { return AstResult(0, "integer overflow"); }
                    value = value * UInt64(10) + digit;
                }
                if (kind == "IntLiteral" && Int64(value) < Int64(0)) {
                    fields.push(astText("spelling", part.text));
                    return astMake(tree, "WideIntLiteral", span, fields);
                }
                fields.push(astInteger(field, Int64(value)));
            } else if (kind == "StringLiteral") { fields.push(astText(field, unquote(part.text))); }
            else { fields.push(astText(field, part.text)); }
        }
        if (name == "VariadicFunction" && field == "modifiers") {
            let tag = makeAstValues();
            tag.push(astText("name", "$variadic"));
            let id = astMake(tree, "Identifier", span, tag);
            if (id.id == 0) { return id; }
            fields.push(astChild(field, id.id));
        }
    }
    if (next != slots.starts.size()) { return AstResult(0, key + ": unexpected slot count"); }
    return astMake(tree, kind, span, fields);
}

// Transparent productions pass their children through. Each constructor
// owns a fresh set of slots and contributes one validated node to its parent.
@private func collect(f: Forest, root: Int, slots: Slots, depth: Int) -> String {
    if (depth > 512) { return "AST nesting limit exceeded"; }
    let stack = makeAstIds();
    stack.push(root);
    while (stack.size() > 0) {
        let top = stack.size() - 1;
        let id = stack.getOr(top, -1);
        stack.removeAt(top);
        let edge = linkAt(f.graph, id);
        if (edge.symbol < 256 || edge.symbol == f.table.layout) { continue; }
        let label = f.table.names.getOr(edge.symbol - 256, "");
        let a = choiceAt(f.graph, edge.choices);
        if (label == "$slot") { slots.starts.push(slots.parts.size()); }
        if (label == "ID" || label == "PATH" || label == "OP" || label == "INT" ||
            label == "FLOAT" || label == "TEXT") {
            slots.parts.push(astText("", toString(f.source.subview(edge.begin, edge.end))));
        } else if (find(view(label), ".") >= 0) {
            let children = Slots(makeAstIds(), makeAstValues());
            let error = collect(f, a.left, children, depth + 1);
            if (error != "") { return error; }
            let result = construct(f.tree, label, AstSpan(f.fileId, edge.begin, edge.end), children);
            if (result.id == 0) { return result.error; }
            slots.parts.push(astChild("", result.id));
        } else {
            if (a.right >= 0) { stack.push(a.right); }
            if (a.left >= 0) { stack.push(a.left); }
        }
    }
    return "";
}

func implodeElite(tree: AstTree, table: ParseTable, parsed: ParseResult, text: String, fileId: Int) -> AstResult {
    if (!parsed.accepted || ambiguityOffset(parsed) >= 0) { return AstResult(0, "expected a unique parse"); }
    let output = Slots(makeAstIds(), makeAstValues());
    let error = collect(Forest(fileId, tree, table, parsed.graph, view(text)), parsed.root, output, 0);
    if (error != "") { return AstResult(0, error); }
    let root = output.parts.getOr(0, astChild("", 0)).child;
    if (output.parts.size() != 1 || astNode(tree, root).kind != "Program") {
        return AstResult(0, "expected Elite.Program");
    }
    return AstResult(root, "");
}
