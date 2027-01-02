import compiler.typesystem.types.Types;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.typesystem.inference.Shapes;
import compiler.translater.declarations.Scope;
import compiler.translater.declarations.Lifecycle;
import std.strings;

@private func invalidIR(s: Scope, id: Int, message: String) -> Int {
    report(s.analysis, id, message);
    return 0;
}

@private func remember(s: Scope, id: Int, handle: IRHandle) -> Int {
    let ir = s.analysis.meta.ir;
    ir.nodes.put(id, handle);
    return id;
}

@private func argumentsOf(t: AstTree, id: Int) -> Symbols {
    let result = makeSymbols();
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "arguments") { result.push(item.child); }
    }
    return result;
}

@private func namedFunction(s: Scope, id: Int) -> Int {
    let a = s.analysis;
    let name = callName(a.tree, id);
    let found = 0;
    if (name == "" || localId(s, name, 0) != 0) { return 0; }
    let candidates = matchingFunctions(s, name);
    for (let i = 0; i < candidates.size(); i++) {
        let fn = candidates.getOr(i, 0);
        if (matchesFunction(s, fn, name)) {
            if (found != 0) { return 0; }
            found = fn;
        }
    }
    return found;
}

@private func signature(t: AstTree, fn: Int) -> String {
    let params = parameters(t, fn);
    let parts = makeTypeParts();
    for (let i = 0; i < params.size(); i++) { parts.push(annotation(t, params.getOr(i, 0), "type")); }
    parts.push(annotation(t, fn, "result"));
    return appliedName(parts, "Fn");
}

@private func scalarLiteral(s: Scope, id: Int, arg: Int, owner: Int) -> Int {
    let t = s.analysis.tree;
    let ty = "Int";
    if (kindOf(t, arg) == "BoolLiteral") { ty = "Bool"; }
    else if (kindOf(t, arg) != "IntLiteral") { return invalidIR(s, id, "Expected a scalar IR constant"); }
    return remember(s, id, IRHandle("constant", ty, owner, arg, makeSymbols()));
}

@private func operation(s: Scope, infer: Fn(Scope, Int, String), resolve: Fn(Scope, Int, Int, Symbols, String), id: Int, owner: Int, op: String, args: Symbols) -> Int {
    let a = s.analysis;
    let t = a.tree;
    let ir = a.meta.ir;
    let draft = ir.nodes.getOr(owner, emptyHandle());
    let count = args.size();
    let first = args.getOr(0, 0);
    let depth = ir.regions.getOr(owner, 0);
    if (op == "build") {
        if (count != 0 || !ir.closed.contains(owner)) { return invalidIR(s, id, "Incomplete FunctionBuilder"); }
        let parts = makeTypeParts();
        for (let i = 0; i < draft.args.size(); i++) {
            let item = ir.nodes.getOr(draft.args.getOr(i, 0), emptyHandle());
            if (item.op == "parameter") { parts.push(item.ty); }
        }
        parts.push(draft.ty);
        return remember(s, id, IRHandle("definition", appliedName(parts, "Fn"), owner, owner, makeSymbols()));
    }
    if (ir.closed.contains(owner)) { return invalidIR(s, id, "FunctionBuilder is closed"); }
    if (op == "constant" && count == 1) { return scalarLiteral(s, id, first, owner); }
    let ty = "";
    let target = 0;
    let start = 0;
    let token = op;
    let effect = false;
    let expected = makeTypeParts();
    if (op == "convert" && count == 2) {
        let key = handleOf(s, infer, resolve, first);
        let input = ir.nodes.getOr(key, emptyHandle());
        let dest = args.getOr(1, 0);
        let name = callName(t, dest);
        ty = canonicalType(substitute(s, name));
        if (input.owner != owner || key == 0) { return invalidIR(s, first, "Expected an expression from this FunctionBuilder"); }
        let tag = kindOf(t, recordFor(s, input.ty)) == "EnumDecl" && !floating(ty);
        if (localId(s, name, 0) != 0 && !s.arguments.contains(name)) {
            return invalidIR(s, dest, "Expected numeric conversion target");
        }
        if (numericWidth(ty) == 0 || (!tag && numericWidth(input.ty) == 0)) {
            return invalidIR(s, id, "Expected numeric conversion");
        }
        let operands = makeSymbols();
        operands.push(key);
        return remember(s, id, IRHandle(op, ty, owner, 0, operands));
    }
    if (op == "getField" && count == 2) {
        let key = handleOf(s, infer, resolve, first);
        let input = ir.nodes.getOr(key, emptyHandle());
        let record = recordFor(s, input.ty);
        let body = childOf(t, record, "body");
        let layout = astNode(t, body);
        let arg = args.getOr(1, 0);
        let name = textOf(t, arg, "value");
        if (input.owner != owner || (input.op != "parameter" && input.op != "local" && input.op != "getField")) {
            return invalidIR(s, id, "Expected an addressable IR operand");
        }
        for (let i = 0; i < layout.count; i++) {
            let slot = astAt(t, body, i);
            if (declName(t, slot.child) == name) {
                let base = makeSymbols();
                base.push(key);
                return remember(s, id, IRHandle(op, annotation(t, slot.child, "type"), owner, slot.child, base));
            }
        }
        return invalidIR(s, id, "Unknown IR field: " + name);
    }
    if (op == "parameter" && count == 1) {
        ty = substitute(s, callName(t, first));
        if (!knownType(s, ty) || ty == "Void") { return invalidIR(s, id, "Invalid IR parameter type"); }
        let prior = ir.nodes.getOr(draft.args.getOr(draft.args.size() - 1, 0), emptyHandle());
        if (prior.op != "" && prior.op != "parameter") { return invalidIR(s, id, "Parameters must precede statements"); }
        start = 1;
        effect = true;
    } else if ((op == "binary" && count == 3) || (op == "unary" && count == 2)) {
        token = textOf(t, first, "value");
        start = 1;
    } else if ((op == "inline" || op == "call") && count > 0) {
        let bound = ir.nodes.getOr(handleOf(s, infer, resolve, first), emptyHandle());
        target = namedFunction(s, first);
        if (bound.op == "function") {
            target = bound.target;
            expected = fnParts(bound.ty);
        } else if (target != 0) {
            if (childOf(t, target, "body") == 0 || hasModifier(t, target, "comptime")) {
                return invalidIR(s, id, "Expected a concrete runtime function");
            }
            expected = fnParts(signature(t, target));
            if (expected.getOr(0, "") == "Type") {
                let operands = makeSymbols();
                for (let i = 1; i < count; i++) {
                    let operand = handleOf(s, infer, resolve, args.getOr(i, 0));
                    if (operand == 0) { return invalidIR(s, id, "Missing generic IR operand"); }
                    operands.push(operand);
                }
                expected = fnParts(resolve(s, id, target, operands));
                let sites = ir.genericSites.getOr(owner, makeSymbols());
                sites.push(id);
                ir.genericSites.put(owner, sites);
            }
        } else if (op == "inline" && kindOf(t, first) == "CallExpr") {
            let factoryResult = infer(s, first);
            if (!startsWith(factoryResult, "Fn(")) { return invalidIR(s, first, "Expected a function result"); }
            expected = fnParts(factoryResult);
            target = first;
            token = "inlineClosure";
        } else {
            return invalidIR(s, id, "Expected one bound runtime function");
        }
        if (expected.size() != count) { return invalidIR(s, id, "Wrong IR argument count"); }
        ty = expected.getOr(count - 1, "");
        start = 1;
    } else if (op == "index" && count == 2) {
        // Checked after both argument handles have been resolved.
    } else if ((op == "local" || op == "emit" || op == "branch" || op == "loop" || op == "ret") && count == 1) {
        effect = true;
    } else if (((op == "end" || op == "ret") && count == 0) || (op == "store" && count == 2)) {
        effect = true;
    } else { return invalidIR(s, id, "Unsupported FunctionBuilder operation or arity: " + op); }

    let inputs = makeSymbols();
    for (let i = start; i < count; i++) {
        let arg = args.getOr(i, 0);
        let key = handleOf(s, infer, resolve, arg);
        let input = ir.nodes.getOr(key, emptyHandle());
        if (input.owner != owner || (input.ty == "Void" && op != "emit") || input.ty == "" || input.op == "builder" || input.op == "definition") {
            return invalidIR(s, arg, "Expected an expression from this FunctionBuilder");
        }
        if (op == "inline" || op == "call") {
            if (input.ty != expected.getOr(i - 1, "")) {
                return invalidIR(s, arg, "IR argument type mismatch");
            }
        }
        inputs.push(key);
    }
    let x = ir.nodes.getOr(inputs.getOr(0, 0), emptyHandle());
    let y = ir.nodes.getOr(inputs.getOr(1, 0), emptyHandle());
    if (op == "index") {
        ty = arrayElement(x.ty);
        if (ty == "" || y.ty != "Int" || (x.op != "parameter" && x.op != "local" && x.op != "getField")) {
            return invalidIR(s, id, "Invalid IR array access");
        }
    } else if (op == "binary") {
        if (x.ty != "Int" || y.ty != x.ty) { return invalidIR(s, id, "Expected matching integer operands"); }
        if (token == "+" || token == "-" || token == "*") { ty = "Int"; }
        else if (token == "<" || token == ">" || token == "<=" || token == ">=" || token == "==" || token == "!=") { ty = "Bool"; }
        else { return invalidIR(s, id, "Unsupported IR operator"); }
    } else if (op == "unary") {
        if ((token != "-" || x.ty != "Int") && (token != "!" || x.ty != "Bool")) { return invalidIR(s, id, "Invalid unary IR operator"); }
        ty = x.ty;
    } else if (op == "local") {
        if (depth != 0) { return invalidIR(s, id, "Builder locals require function scope"); }
        ty = x.ty;
    } else if (op == "store") {
        if (x.op != "local" || x.ty != y.ty || managedType(a, s.unit, x.ty)) { return invalidIR(s, id, "Invalid IR store"); }
    } else if (op == "branch" || op == "loop") {
        if (x.ty != "Bool" || depth >= 64) { return invalidIR(s, id, "Invalid IR condition or depth"); }
        ir.regions.put(owner, depth + 1);
    } else if (op == "end") {
        if (depth == 0) { return invalidIR(s, id, "No open FunctionBuilder region"); }
        ir.regions.put(owner, depth - 1);
    } else if (op == "ret") {
        if (depth != 0) { return invalidIR(s, id, "Unclosed FunctionBuilder region"); }
        if ((draft.ty == "Void" && count != 0) || (draft.ty != "Void" && x.ty != draft.ty)) { return invalidIR(s, id, "IR return type mismatch"); }
        ir.closed.add(owner);
    }
    let key = remember(s, id, IRHandle(token, ty, owner, target, inputs));
    if (effect) {
        if (draft.target != ir.control.getOr(ir.control.size() - 1, 0)) {
            return invalidIR(s, id, "Runtime control flow cannot mutate an outer FunctionBuilder");
        }
        draft.args.push(key);
    }
    return key;
}

@private func literalIndex(t: AstTree, id: Int) -> Int {
    if (kindOf(t, id) != "IntLiteral") { return -1; }
    let value = astGet(t, id, "value");
    return Int(value.number);
}

// A shared definition alone is insufficient. A source operand may refer to
// a binding in a sibling branch, or one initialized after the new use.
@private func visibleAt(t: AstTree, root: Int, use: Int, visible: Assigned) -> Bool {
    if (root == use) { return true; }
    let node = astNode(t, root);
    for (let i = 0; i < node.count; i++) {
        let child = astAt(t, root, i);
        if (child.child == 0 || !visibleAt(t, child.child, use, visible)) { continue; }
        if (node.kind == "Block" || node.kind == "ForStmt" || node.kind == "FunctionDecl") {
            for (let j = 0; j < i; j++) {
                let prior = astAt(t, root, j);
                if (prior.child != 0) { visible.add(prior.child); }
            }
        }
        return true;
    }
    return false;
}

@private func validOperand(a: Analysis, expr: Int, visible: Assigned) -> Bool {
    let node = astNode(a.tree, expr);
    if (node.kind == "Identifier") {
        let decl = a.bindings.getOr(expr, 0);
        let kind = kindOf(a.tree, decl);
        if (kind == "VarDecl" || kind == "Parameter") { return visible.contains(decl); }
    }
    for (let i = 0; i < node.count; i++) {
        let item = astAt(a.tree, expr, i);
        if (item.child != 0 && !validOperand(a, item.child, visible)) { return false; }
    }
    return true;
}

// A reflected view keeps the selected definition as well as the bound
// source node. Replacements are overlays, never mutations of that node.
@private func viewNode(s: Scope, id: Int, root: Int, node: Int) -> Int {
    let a = s.analysis;
    let def = a.meta.ir.nodes.getOr(root, emptyHandle());
    if (node == 0) { return invalidIR(s, id, "Missing reflected node"); }
    let source = node;
    for (let i = 0; i < def.args.size(); i += 2) {
        if (def.args.getOr(i, 0) == node) { source = def.args.getOr(i + 1, 0); }
    }
    let ty = a.types.getOr(node, "");
    if (kindOf(a.tree, node) == "Parameter") { ty = annotation(a.tree, node, "type"); }
    return remember(s, id, IRHandle("view", ty, root, source, makeSymbols()));
}

// Generated definitions do not have a source statement for each IR node.
// Keep the builder's typed operand IDs, excluding parameters and end markers
// from block indexing. A region owns all operations up to its matching end.
@private func generatedView(s: Scope, id: Int, root: Int, original: Int) -> Int {
    let key = original;
    let nodes = s.analysis.meta.ir.nodes;
    let def = nodes.getOr(root, emptyHandle());
    for (let i = 0; i < def.args.size(); i += 2) {
        if (def.args.getOr(i, 0) == key) { key = def.args.getOr(i + 1, 0); break; }
    }
    let item = nodes.getOr(key, emptyHandle());
    if (item.op == "") { return invalidIR(s, id, "Missing generated IR operand"); }
    return remember(s, id, IRHandle("generatedView", item.ty, root, key, makeSymbols()));
}

@private func generatedBlock(s: Scope, id: Int, root: Int, region: Int) -> Int {
    let nodes = s.analysis.meta.ir.nodes;
    let def = nodes.getOr(root, emptyHandle());
    let draft = nodes.getOr(def.owner, emptyHandle());
    let statements = makeSymbols();
    let active = region == 0;
    let depth = 0;
    for (let i = 0; i < draft.args.size(); i++) {
        let key = draft.args.getOr(i, 0);
        if (!active) { active = key == region; continue; }
        let item = nodes.getOr(key, emptyHandle());
        if (item.op == "parameter") { continue; }
        if (item.op == "end") {
            if (depth == 0) { break; }
            depth--;
            continue;
        }
        if (depth == 0) { statements.push(key); }
        if (item.op == "branch" || item.op == "loop") { depth++; }
    }
    return remember(s, id, IRHandle("generatedBlock", "", root, region, statements));
}

@private func bindingOf(a: Analysis, h: IRHandle) -> Int {
    if (h.op == "definition" || h.op == "function") { return h.target; }
    if (h.op == "generatedView") {
        let item = a.meta.ir.nodes.getOr(h.target, emptyHandle());
        if (item.op == "call") { return item.target; }
        if (item.op == "parameter" || item.op == "local") { return h.target; }
    }
    if (h.op == "view" && kindOf(a.tree, h.target) == "Identifier") { return a.bindings.getOr(h.target, 0); }
    if (h.op == "view" && kindOf(a.tree, h.target) == "Parameter") { return h.target; }
    if (h.op == "view" && kindOf(a.tree, h.target) == "CallExpr") {
        return a.bindings.getOr(childOf(a.tree, h.target, "callee"), 0);
    }
    return 0;
}

@private func property(s: Scope, id: Int, flag: Bool) -> Int {
    let value = 0;
    if (flag) { value = 1; }
    s.analysis.meta.ir.values.put(id, value);
    return remember(s, id, IRHandle("value", "Bool", 0, 0, makeSymbols()));
}

@private func handleOf(s: Scope, infer: Fn(Scope, Int, String), resolve: Fn(Scope, Int, Int, Symbols, String), id: Int) -> Int {
    let a = s.analysis;
    let t = a.tree;
    let ir = a.meta.ir;
    if (ir.nodes.contains(id)) { return id; }
    let kind = kindOf(t, id);
    if (kind == "Identifier") {
        let decl = localId(s, textOf(t, id, "name"), 0);
        let init = childOf(t, decl, "initializer");
        if (ir.nodes.contains(init)) { return init; }
        return 0;
    }
    if (kind == "IndexExpr" || kind == "MemberExpr") {
        let key = handleOf(s, infer, resolve, childOf(t, id, "object"));
        if (key == 0) { return 0; }
        let obj = ir.nodes.getOr(key, emptyHandle());
        if (kind == "IndexExpr" && obj.op == "generatedBlock") {
            let index = literalIndex(t, childOf(t, id, "indices"));
            return generatedView(s, id, obj.owner, obj.args.getOr(index, 0));
        }
        if (kind == "IndexExpr" && obj.op == "view" && kindOf(t, obj.target) == "Block") {
            let index = literalIndex(t, childOf(t, id, "indices"));
            let block = astNode(t, obj.target);
            if (index < 0 || index >= block.count) { return invalidIR(s, id, "IR statement index out of bounds"); }
            let stmt = astAt(t, obj.target, index);
            return viewNode(s, id, obj.owner, stmt.child);
        }
        let member = textOf(t, childOf(t, id, "member"), "name");
        if (member == "node") { return remember(s, id, obj); }
        if (obj.op == "definition" && member == "hasBody") {
            return property(s, id, obj.owner != 0 || childOf(t, obj.target, "body") != 0);
        }
        if (obj.op == "generatedView") {
            let item = ir.nodes.getOr(obj.target, emptyHandle());
            if (member == "isConstant") { return property(s, id, item.op == "constant"); }
            if (member == "value" && item.op == "constant") { return scalarLiteral(s, id, item.target, 0); }
            if (member == "hasElseBranch" && item.op == "branch") { return property(s, id, false); }
            if (member == "hasCondition" && item.op == "loop") { return property(s, id, true); }
            if ((member == "thenBranch" && item.op == "branch") || (member == "body" && item.op == "loop")) {
                return generatedBlock(s, id, obj.owner, obj.target);
            }
            if (member == "argumentCount" && item.op == "call") {
                a.meta.ir.values.put(id, item.args.size());
                return remember(s, id, IRHandle("value", "Int", 0, 0, makeSymbols()));
            }
            if (member == "left" || member == "operand" || member == "condition") {
                return generatedView(s, id, obj.owner, item.args.getOr(0, 0));
            }
            if (member == "right") { return generatedView(s, id, obj.owner, item.args.getOr(1, 0)); }
        }
        if (obj.op == "view") {
            let sourceKind = kindOf(t, obj.target);
            if (member == "hasElseBranch" && sourceKind == "IfStmt") {
                return property(s, id, childOf(t, obj.target, "elseBranch") != 0);
            }
            if (member == "isConstant") {
                return property(s, id, sourceKind == "IntLiteral" || sourceKind == "BoolLiteral");
            }
            if (member == "hasCondition") { return property(s, id, childOf(t, obj.target, "condition") != 0); }
            if (member == "argumentCount" && sourceKind == "CallExpr") {
                let items = argumentsOf(t, obj.target);
                a.meta.ir.values.put(id, items.size());
                return remember(s, id, IRHandle("value", "Int", 0, 0, makeSymbols()));
            }
            if (member == "left" || member == "right" || member == "operand" || member == "body" ||
                member == "thenBranch" || member == "elseBranch" || member == "condition") {
                return viewNode(s, id, obj.owner, childOf(t, obj.target, member));
            }
        }
        if (member == "value" && obj.op == "view") {
            return scalarLiteral(s, id, obj.target, 0);
        }
        if (member == "parameterCount" && obj.op == "definition") {
            let params = fnParts(obj.ty);
            a.meta.ir.values.put(id, params.size() - 1);
            return remember(s, id, IRHandle("value", "Int", 0, 0, makeSymbols()));
        }
        if (member == "type" || member == "result" || member == "valueType") {
            let ty = obj.ty;
            if (obj.op == "definition") {
                let parts = fnParts(obj.ty);
                ty = parts.getOr(parts.size() - 1, "");
            }
            return remember(s, id, IRHandle("type", ty, 0, 0, makeSymbols()));
        }
        return 0;
    }
    if (kind != "CallExpr") { return 0; }
    let callee = childOf(t, id, "callee");
    if (kindOf(t, callee) == "MemberExpr") {
        let base = handleOf(s, infer, resolve, childOf(t, callee, "object"));
        if (base == 0) { return 0; }
        let obj = ir.nodes.getOr(base, emptyHandle());
        let op = textOf(t, childOf(t, callee, "member"), "name");
        let args = argumentsOf(t, id);
        if (obj.op == "builder") { return operation(s, infer, resolve, id, base, op, args); }
        if (op == "sameBinding" && args.size() == 1) {
            let right = handleOf(s, infer, resolve, args.getOr(0, 0));
            let lhs = bindingOf(a, obj);
            let rhs = bindingOf(a, ir.nodes.getOr(right, emptyHandle()));
            if (lhs == 0 || rhs == 0) { return invalidIR(s, id, "Expected bound IR nodes"); }
            let result = 0;
            if (lhs == rhs) { result = 1; }
            a.meta.ir.values.put(id, result);
            return remember(s, id, IRHandle("value", "Bool", 0, 0, makeSymbols()));
        }
        return 0;
    }
    let name = callName(t, callee);
    if (name != "functionOf" && name != "irNewFunction" && name != "irOf" && name != "irConstant" &&
        name != "irFunction" && name != "irCall" && name != "irArgument" && name != "irBody" &&
        name != "irIf" && name != "irElse" && name != "irLoop" && name != "irLoopCondition" &&
        name != "irUnary" && name != "irBinary" && name != "irExpression" &&
        name != "irStatement" && name != "irParameter" && name != "irReturnValue" && name != "replaceIR" && name != "sameType") { return 0; }
    if (localId(s, name, 0) != 0) { return 0; }
    let candidates = matchingFunctions(s, name);
    for (let i = 0; i < candidates.size(); i++) {
        if (matchesFunction(s, candidates.getOr(i, 0), name)) { return 0; }
    }
    let args = argumentsOf(t, id);
    let first = args.getOr(0, 0);
    if (name == "irNewFunction" && args.size() == 1) {
        let ty = substitute(s, callName(t, first));
        if (!knownType(s, ty)) { return invalidIR(s, id, "Invalid IR result type"); }
        return remember(s, id, IRHandle("builder", ty, id, ir.control.getOr(ir.control.size() - 1, 0), makeSymbols()));
    }
    if (name == "irConstant" && args.size() == 1) { return scalarLiteral(s, id, first, 0); }
    let key = handleOf(s, infer, resolve, first);
    let arg = ir.nodes.getOr(key, emptyHandle());
    if (name == "irOf" && args.size() == 1) {
        if (arg.op == "function") {
            let def = ir.nodes.getOr(arg.owner, emptyHandle());
            return remember(s, id, IRHandle("definition", arg.ty, def.owner, arg.target, makeSymbols()));
        }
        let fn = namedFunction(s, first);
        if (fn == 0) { return invalidIR(s, id, "Expected one concrete function"); }
        return remember(s, id, IRHandle("definition", signature(t, fn), 0, fn, makeSymbols()));
    }
    if (name == "functionOf" && args.size() == 1 && arg.op == "definition") {
        if (arg.owner == 0 && (childOf(t, arg.target, "body") == 0 || hasModifier(t, arg.target, "comptime"))) {
            return invalidIR(s, id, "Expected a concrete runtime definition");
        }
        let identity = arg.target;
        if (arg.args.size() != 0) { identity = key; }
        let site = ir.materialized.getOr(identity, 0);
        if (site == 0) {
            site = id;
            ir.materialized.put(identity, site);
            ir.functions.push(site);
        }
        return remember(s, id, IRHandle("function", arg.ty, key, site, makeSymbols()));
    }
    if (name == "irFunction" && arg.op == "definition" && args.size() == 1) { return remember(s, id, arg); }
    if (name == "irBody" && arg.op == "definition" && args.size() == 1) {
        if (arg.owner != 0) { return generatedBlock(s, id, key, 0); }
        return viewNode(s, id, key, childOf(t, arg.target, "body"));
    }
    if (arg.op == "generatedBlock" && name == "irStatement" && args.size() == 2) {
        let index = literalIndex(t, args.getOr(1, 0));
        return generatedView(s, id, arg.owner, arg.args.getOr(index, 0));
    }
    if (arg.op == "generatedView") {
        let item = ir.nodes.getOr(arg.target, emptyHandle());
        if (name == "irArgument" && args.size() == 2 && item.op == "call") {
            let index = literalIndex(t, args.getOr(1, 0));
            return generatedView(s, id, arg.owner, item.args.getOr(index, 0));
        }
        if (args.size() == 1) {
            if ((name == "irReturnValue" && item.op == "ret") || (name == "irLoopCondition" && item.op == "loop")) {
                return generatedView(s, id, arg.owner, item.args.getOr(0, 0));
            }
            if ((name == "irCall" && item.op == "call") || (name == "irIf" && item.op == "branch") ||
                (name == "irLoop" && item.op == "loop") || (name == "irExpression" && item.ty != "") ||
                (name == "irUnary" && (item.op == "-" || item.op == "!") && item.args.size() == 1) ||
                (name == "irBinary" && item.args.size() == 2 && item.ty != "" && item.target == 0 && item.op != "index")) {
                return remember(s, id, arg);
            }
        }
    }
    if (arg.op == "view" && args.size() == 1) {
        let sourceKind = kindOf(t, arg.target);
        let loop = sourceKind == "WhileStmt" || sourceKind == "ForStmt";
        if ((name == "irIf" && sourceKind == "IfStmt") || (name == "irLoop" && loop) ||
            (name == "irUnary" && sourceKind == "UnaryExpr") || (name == "irBinary" && sourceKind == "BinaryExpr") ||
            (name == "irExpression" && arg.ty != "")) { return remember(s, id, arg); }
        if (name == "irElse" && sourceKind == "IfStmt") { return viewNode(s, id, arg.owner, childOf(t, arg.target, "elseBranch")); }
        if (name == "irLoopCondition" && loop) { return viewNode(s, id, arg.owner, childOf(t, arg.target, "condition")); }
    }
    if (name == "irParameter" && arg.op == "definition" && args.size() == 2) {
        if (arg.owner != 0) {
            let draft = ir.nodes.getOr(arg.owner, emptyHandle());
            let slot = draft.args.getOr(literalIndex(t, args.getOr(1, 0)), 0);
            let param = ir.nodes.getOr(slot, emptyHandle());
            if (param.op != "parameter") { return invalidIR(s, id, "IR parameter index out of bounds"); }
            return generatedView(s, id, key, slot);
        }
        let params = parameters(t, arg.target);
        return viewNode(s, id, key, params.getOr(literalIndex(t, args.getOr(1, 0)), 0));
    }
    if (name == "irStatement" && arg.op == "view" && kindOf(t, arg.target) == "Block" && args.size() == 2) {
        let index = literalIndex(t, args.getOr(1, 0));
        let block = astNode(t, arg.target);
        if (index < 0 || index >= block.count) { return invalidIR(s, id, "IR statement index out of bounds"); }
        let stmt = astAt(t, arg.target, index);
        return viewNode(s, id, arg.owner, stmt.child);
    }
    if (name == "irReturnValue" && arg.op == "view" && kindOf(t, arg.target) == "ReturnStmt" && args.size() == 1) {
        return viewNode(s, id, arg.owner, childOf(t, arg.target, "value"));
    }
    if (arg.op == "view" && kindOf(t, arg.target) == "CallExpr") {
        if (name == "irCall" && args.size() == 1) { return remember(s, id, arg); }
        if (name == "irArgument" && args.size() == 2) {
            let inputs = argumentsOf(t, arg.target);
            return viewNode(s, id, arg.owner, inputs.getOr(literalIndex(t, args.getOr(1, 0)), 0));
        }
    }
    if (name == "replaceIR" && arg.op == "definition" && args.size() == 3) {
        let old = ir.nodes.getOr(handleOf(s, infer, resolve, args.getOr(1, 0)), emptyHandle());
        let replacement = handleOf(s, infer, resolve, args.getOr(2, 0));
        let fresh = ir.nodes.getOr(replacement, emptyHandle());
        let literal = fresh.op == "constant" && fresh.owner == 0;
        let view = "view";
        if (arg.owner != 0) { view = "generatedView"; }
        let bound = fresh.op == view && fresh.owner == key && kindOf(t, fresh.target) != "Parameter";
        if (old.op != view || old.owner != key || old.ty == "" || old.ty == "Void" ||
            kindOf(t, old.target) == "Parameter" || (!literal && !bound) || old.ty != fresh.ty) {
            return invalidIR(s, id, "Invalid IR replacement type or owner");
        }
        if (bound && arg.owner == 0) {
            let visible = makeAssigned();
            if (!visibleAt(t, arg.target, old.target, visible) || !validOperand(a, fresh.target, visible)) {
                return invalidIR(s, id, "IR replacement references an unavailable binding");
            }
        }
        if (!literal || arg.owner == 0) { replacement = fresh.target; }
        if (replacement == old.target) { return remember(s, id, arg); }
        let patch = makeSymbols();
        for (let i = 0; i < arg.args.size(); i++) { patch.push(arg.args.getOr(i, 0)); }
        for (let i = 0; i < patch.size(); i += 2) {
            if (patch.getOr(i + 1, 0) == old.target) {
                patch.set(i + 1, replacement);
                return remember(s, id, IRHandle("definition", arg.ty, arg.owner, arg.target, patch));
            }
        }
        patch.push(old.target);
        patch.push(replacement);
        return remember(s, id, IRHandle("definition", arg.ty, arg.owner, arg.target, patch));
    }
    if (name == "sameType" && args.size() == 2 && arg.op == "type") {
        let other = args.getOr(1, 0);
        let ty = callName(t, other);
        let rhs = ir.nodes.getOr(handleOf(s, infer, resolve, other), emptyHandle());
        if (rhs.op == "type") { ty = rhs.ty; }
        let result = 0;
        if (ty == arg.ty && ty != "") { result = 1; }
        a.meta.ir.values.put(id, result);
        return remember(s, id, IRHandle("value", "Bool", 0, 0, makeSymbols()));
    }
    if (name == "sameType") { return 0; }
    return invalidIR(s, id, "Invalid typed IR operation: " + name);
}

func builderType(s: Scope, infer: Fn(Scope, Int, String), resolve: Fn(Scope, Int, Int, Symbols, String), id: Int) -> String {
    let key = handleOf(s, infer, resolve, id);
    if (key == 0) { return ""; }
    let a = s.analysis;
    let h = a.meta.ir.nodes.getOr(key, emptyHandle());
    // Drafts survive inference passes. Commit their specialization sites
    // only when checking the final materialization in its owning analysis.
    if (s.checking && h.op == "function") {
        let def = a.meta.ir.nodes.getOr(h.owner, emptyHandle());
        let sites = a.meta.ir.genericSites.getOr(def.owner, makeSymbols());
        for (let i = 0; i < sites.size(); i++) {
            let site = sites.getOr(i, 0);
            if (a.calls.contains(site)) { continue; }
            let item = a.meta.ir.nodes.getOr(site, emptyHandle());
            resolve(s, site, item.target, item.args);
        }
    }
    if (h.op == "function" || h.op == "value") { return h.ty; }
    if (h.op == "constant" && h.owner == 0 && kindOf(a.tree, id) == "MemberExpr") {
        let literal = astGet(a.tree, h.target, "value");
        a.meta.ir.values.put(id, Int(literal.number));
        return h.ty;
    }
    if (h.op == "builder") { return "FunctionBuilder"; }
    return "IRNode";
}
