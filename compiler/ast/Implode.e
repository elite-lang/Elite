import compiler.grammar.Operators;
import compiler.ast.Bindings;
import compiler.grammar.Projection;
import compiler.grammar.Reader;
import compiler.ast.Schema;
import compiler.ast.Tree;
import compiler.grammar.Grammar;
import compiler.parser.Sglr;
import std.strings;

struct Implosion {
    let grammar: Grammar;
    let graph: StackGraph;
    let source: String;
    let tree: AstTree;
    let typed: Bool;
    let fileId: Int;
}

// Anonymous productions (including list spines) forward their children.
// Consume lexical values and completed nodes in schema order.
@private func construct(tree: AstTree, kind: String, span: AstSpan, args: AstValues) -> AstResult {
    if (kind == "IntLiteral" && args.size() == 1) {
        let token = args.getOr(0, astText("", ""));
        let digits = view(token.text);
        let magnitude = UInt64(0);
        for (let k = 0; k < digits.size(); k++) {
            let digit = digits.byteAt(k) - 48;
            if (digit < 0 || digit > 9 || magnitude > (UInt64(18446744073709551615) - UInt64(digit)) / UInt64(10)) {
                return AstResult(0, "invalid integer " + token.text);
            }
            magnitude = magnitude * UInt64(10) + UInt64(digit);
        }
        let values = makeAstValues();
        if (magnitude > UInt64(18446744073709551615) / UInt64(2)) {
            values.push(astText("spelling", token.text));
            return astMake(tree, "WideIntLiteral", span, values);
        }
        values.push(astInteger("value", Int64(magnitude)));
        return astMake(tree, kind, span, values);
    }
    let schema = view(astSchema(kind));
    if (schema.size() == 0) { return AstResult(0, "unknown AST constructor " + kind); }
    let pos = schema.find("|") + 1;
    let fields = makeAstValues();
    let i = 0;
    while (pos < schema.size()) {
        let spec = astRule(schema, pos);
        pos = spec.next;
        while (i < args.size()) {
            let arg = args.getOr(i, astText("", ""));
            if (arg.tag == "Absent" && spec.count == "?") { i++; break; }
            if (arg.tag == "Text" && spec.target == "Text") {
                fields.push(astText(spec.field, arg.text));
            } else if (arg.tag == "Text" && spec.target == "Integer") {
                let n = parseInt(arg.text);
                if (!n.ok) { return AstResult(0, "invalid integer " + arg.text); }
                fields.push(astInteger(spec.field, Int64(n.value)));
            } else if (arg.tag == "Child" && spec.target != "Text" && spec.target != "Integer") {
                let child = astNode(tree, arg.child);
                // Type-only record families retain the parameter names in the AST.
                if (kind == "GenericStructDecl" && child.kind == "Parameter") {
                    let ty = astGet(tree, arg.child, "type");
                    let label = astGet(tree, ty.child, "name");
                    let base = astNode(tree, ty.child);
                    if (child.count != 2 || base.kind != "NamedType" || label.text != "Type") {
                        return AstResult(0, "unsupported record parameter");
                    }
                    arg = astGet(tree, arg.child, "name");
                    child = astNode(tree, arg.child);
                }
                if (kind == "Parameter" && spec.field == "modifiers") {
                    let next = args.getOr(i + 1, astText("", ""));
                    let following = astNode(tree, next.child);
                    if (following.kind != "Identifier") { break; }
                }
                if (spec.target != "Syntax" && spec.target != child.kind && spec.target != child.category
                    && !(spec.target == "Stmt" && child.category == "Decl")) { break; }
                fields.push(astChild(spec.field, arg.child));
            } else { break; }
            i++;
            if (spec.count != "+" && spec.count != "*") { break; }
        }
    }
    if (i != args.size()) { return AstResult(0, "unexpected argument to " + kind); }
    return astMake(tree, kind, span, fields);
}

@private func collect(ctx: Implosion, id: Int, args: AstValues, depth: Int) -> String {
    if (id < 0) { return ""; }
    if (depth > 512) { return "parse tree too deep"; }
    let edge = linkAt(ctx.graph, id);
    if (edge.symbol < 256) { return ""; }
    let name = ctx.grammar.names.getOr(edge.symbol - 256, "");
    if (endsWith(name, ".#layout")) { return ""; }
    if (ctx.grammar.lexical.contains(name)) {
        args.push(astText("", view(ctx.source).subview(edge.begin, edge.end).toString()));
        return "";
    }
    let choice = choiceAt(ctx.graph, edge.choices);
    if (ctx.typed && ctx.grammar.absent.contains(choice.rule)) {
        args.push(AstValue("", "Absent", "", 0, 0, 0));
        return "";
    }
    let kind = ctx.grammar.constructors.getOr(choice.rule, "");
    let children = args;
    if (kind != "") { children = makeAstValues(); }
    let error = collect(ctx, choice.left, children, depth + 1);
    if (error != "") { return error; }
    error = collect(ctx, choice.right, children, depth + 1);
    if (error != "" || kind == "") { return error; }
    if (ctx.typed) {
        if (ctx.grammar.operators.contains(choice.rule)) {
            let binding = ctx.grammar.operators.getOr(choice.rule, OperatorBinding("", ""));
            children.insert(0, astText("", binding.op));
            kind = binding.kind;
        } else if (ctx.grammar.eliteRules.contains(choice.rule)) { kind = bindElite(kind, children); }
        if (kind == "NewArray") {
            let fields = makeAstValues();
            for (let i = 0; i < children.size(); i++) {
                let child = children.getOr(i, astText("", ""));
                let field = "dimensions";
                if (i == 0) { field = "type"; }
                fields.push(astChild(field, child.child));
            }
            let created = astMake(ctx.tree, "NewExpr", AstSpan(ctx.fileId, edge.begin, edge.end), fields);
            if (created.error != "") { return created.error; }
            args.push(astChild("", created.id));
            return "";
        }
        if (kind == "FunctionDecl") { children = functionFields(ctx.tree, children); }
        let node = construct(ctx.tree, kind, AstSpan(ctx.fileId, edge.begin, edge.end), children);
        if (node.error != "") { return node.error; }
        args.push(astChild("", node.id));
    } else {
        args.push(astText("", kind + "(" + treeText(children) + ")"));
    }
    return "";
}

func treeText(args: AstValues) -> String {
    let out = stringBuilder();
    for (let i = 0; i < args.size(); i++) {
        if (i > 0) { out.append(", "); }
        out.append(args.getOr(i, astText("", "")).text);
    }
    return out.toString();
}

func implodeUnique(ctx: Implosion, parsed: ParseResult, args: AstValues) -> String {
    if (!parsed.accepted || grammarConflict(ctx.grammar, parsed) >= 0) { return "expected a unique parse"; }
    return collect(ctx, parsed.root, args, 0);
}
