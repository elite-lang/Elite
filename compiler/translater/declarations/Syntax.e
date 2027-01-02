import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;
import compiler.ast;
import compiler.ast.Catalog;
import compiler.source;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import std.strings;

// Syntax and arrays are arena snapshots. Scalars are ordinary literal nodes
// so the existing type checker can consume a folded query directly.
struct FragmentValue { let id: Int; let tag: String; let error: String; }
specialize FragmentArgs = std.SharedVector(FragmentValue);
struct FragmentBinding { let name: String; let value: FragmentValue; }
specialize FragmentBindings = std.SharedVector(FragmentBinding);
struct Expansion {
    let names: Names;
    let records: Symbols;
    let tree: AstTree;
    let files: SourceFiles;
    let locals: FragmentBindings;
    let generators: Symbols;
    let depth: Int;
    let parentKind: String;
    let parentField: String;
    let rules: Bool;
}

@private func declaredFunction(t: AstTree, name: String) -> Bool {
    for (let i = 1; i <= t.nodes.size(); i++) {
        if (kindOf(t, i) == "FunctionDecl" && declName(t, i) == name) { return true; }
    }
    return false;
}
@private func plain(id: Int) -> FragmentValue { return FragmentValue(id, "", ""); }
@private func fragment(id: Int) -> FragmentValue { return FragmentValue(id, "Syntax", ""); }
@private func invalidSyntax(message: String) -> FragmentValue { return FragmentValue(0, "", message); }
@private func built(r: AstResult, tag: String) -> FragmentValue { return FragmentValue(r.id, tag, r.error); }

@private func scalar(t: AstTree, at: Int, kind: String, value: AstValue) -> FragmentValue {
    let fields = makeAstValues();
    fields.push(value);
    let node = astNode(t, at);
    return built(astMake(t, kind, node.span, fields), "scalar");
}
@private func spelling(t: AstTree, at: Int, value: String) -> FragmentValue {
    return scalar(t, at, "StringLiteral", astText("value", value));
}
@private func numberValue(t: AstTree, at: Int, value: Int) -> FragmentValue {
    return scalar(t, at, "IntLiteral", astInteger("value", Int64(value)));
}
@private func truth(t: AstTree, at: Int, value: Bool) -> FragmentValue {
    if (value) { return scalar(t, at, "BoolLiteral", astInteger("value", 1)); }
    return scalar(t, at, "BoolLiteral", astInteger("value", 0));
}
@private func indexValue(t: AstTree, arg: FragmentValue) -> Int {
    if (arg.tag == "Syntax" || kindOf(t, arg.id) != "IntLiteral") { return -1; }
    let field = astGet(t, arg.id, "value");
    if (field.number < 0 || field.number > 2147483647) { return -1; }
    return Int(field.number);
}

// Rebuild bottom-up. A replacement is final and is never visited again.
struct SyntaxEdit {
    let kind: String;
    let fn: Int;
    let args: FragmentArgs;
    let used: Assigned;
}

@private func transformSyntax(s: Expansion, edit: SyntaxEdit, id: Int, parent: String, edge: String) -> FragmentValue {
    let t = s.tree;
    let node = astNode(t, id);
    if (node.kind == "SpliceExpr") { return fragment(id); }
    let fields = makeAstValues();
    let changed = false;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag == "Child") {
            let next = transformSyntax(s, edit, item.child, "Elite." + node.kind, item.field);
            if (next.error != "") { return next; }
            if (next.id != item.child) { changed = true; item = astChild(item.field, next.id); }
        } else if (edit.fn == 0 && item.field == "name" &&
                   (node.kind == "Identifier" || node.kind == "NamedType" || node.kind == "NamedArg")) {
            for (let j = 0; j < edit.args.size(); j = j + 2) {
                let key = edit.args.getOr(j, plain(0));
                if (item.text != textOf(t, key.id, "value")) { continue; }
                edit.used.add(j);
                let replacement = edit.args.getOr(j + 1, plain(0));
                if (node.kind == "Identifier" || kindOf(t, replacement.id) != "Identifier") {
                    if (node.kind != "NamedType" && kindOf(t, replacement.id) != "Identifier") {
                        return invalidSyntax("expected identifier for " + item.text);
                    }
                    return replacement;
                }
                item = astText("name", textOf(t, replacement.id, "name"));
                changed = true;
                break;
            }
        }
        fields.push(item);
    }
    let result = fragment(id);
    if (changed) { result = built(astRebuild(t, id, fields), "Syntax"); }
    if (result.error != "" || edit.fn == 0 || edit.kind != "Elite." + node.kind) { return result; }
    let args = makeFragmentArgs();
    args.push(result);
    for (let i = 2; i < edit.args.size(); i++) { args.push(edit.args.getOr(i, plain(0))); }
    let scope = Expansion(s.names, s.records, t, s.files, s.locals, s.generators, s.depth, parent, edge, s.rules);
    let replacement = invokeSyntax(scope, edit.fn, args);
    if (replacement.error == "" && replacement.tag != "Syntax") { return invalidSyntax("rewrite expects Syntax"); }
    return replacement;
}

@private func editSyntax(s: Expansion, id: Int, op: String, args: FragmentArgs) -> FragmentValue {
    let t = s.tree;
    let edit = SyntaxEdit("", 0, args, makeAssigned());
    if (op == "rewrite") {
        let key = args.getOr(0, plain(0));
        let callback = args.getOr(1, plain(0));
        edit.kind = textOf(t, key.id, "value");
        edit.fn = lookupGenerator(s, callback.id);
        if (edit.fn <= 0 || kindOf(t, key.id) != "StringLiteral") { return invalidSyntax("invalid syntax rewrite"); }
    } else {
        if (args.size() == 0 || args.size() % 2 != 0) { return invalidSyntax("expected syntax placeholder pairs"); }
        for (let i = 0; i < args.size(); i = i + 2) {
            let key = args.getOr(i, plain(0));
            let value = args.getOr(i + 1, plain(0));
            let node = astNode(t, value.id);
            if (kindOf(t, key.id) != "StringLiteral" || value.tag != "Syntax" ||
                (node.kind != "Identifier" && node.category != "TypeExpr")) {
                return invalidSyntax("invalid syntax placeholder");
            }
            for (let j = 0; j < i; j = j + 2) {
                let prior = args.getOr(j, plain(0));
                if (textOf(t, prior.id, "value") == textOf(t, key.id, "value")) {
                    return invalidSyntax("duplicate syntax placeholder");
                }
            }
        }
    }
    let result = transformSyntax(s, edit, id, "", "");
    if (result.error == "" && edit.fn == 0 && edit.used.size() != args.size() / 2) {
        return invalidSyntax("unused syntax placeholder");
    }
    return result;
}

@private func sortedSyntax(t: AstTree, id: Int, key: String) -> FragmentValue {
    let node = astNode(t, id);
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        fields.push(item);
        if (item.field != key) { continue; }
        let name = declName(t, item.child);
        if (name == "") { return invalidSyntax("expected named syntax nodes"); }
        let j = i;
        while (j > 0) {
            let prior = fields.getOr(j - 1, astText("", ""));
            if (prior.field != key || !(name < declName(t, prior.child))) { break; }
            fields.set(j, prior);
            j--;
        }
        fields.set(j, item);
    }
    return built(astRebuild(t, id, fields), "Syntax");
}

@private func inspectSyntax(s: Expansion, at: Int, base: FragmentValue, op: String,
                            args: FragmentArgs, property: Bool) -> FragmentValue {
    let t = s.tree;
    let node = astNode(t, base.id);
    let n = args.size();
    let first = args.getOr(0, plain(0));
    let second = args.getOr(1, plain(0));
    if (!property && (op == "rewrite" || op == "instantiate") && base.tag == "Syntax") {
        return editSyntax(s, base.id, op, args);
    }
    let rule = view(nodeSchema(t, node.kind));
    let pos = rule.find("|") + 1;
    let count = 0;
    let key = textOf(t, first.id, "value");
    let spec = AstRule("", "", "", 0);
    let insertion = node.count;
    while (pos < rule.size()) {
        let field = astRule(rule, pos);
        if (op == "fieldName" && n == 1 && count == indexValue(t, first)) {
            return spelling(t, at, field.field);
        }
        if (field.field == key) { spec = field; }
        else if (spec.next > 0 && insertion == node.count) {
            for (let i = 0; i < node.count; i++) {
                let item = astAt(t, base.id, i);
                if (item.field == field.field) { insertion = i; break; }
            }
        }
        pos = field.next;
        count++;
    }
    let children = 0;
    let size = 0;
    let matches = 0;
    let found = 0;
    let index = 0;
    if (n == 3 || (n == 2 && (op == "child" || op == "withoutChild"))) {
        index = indexValue(t, args.getOr(n - 1, plain(0)));
    }
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, base.id, i);
        if (item.field == key) { size++; }
        if (item.tag != "Child") { continue; }
        if (op == "[]" && n == 1 && children == indexValue(t, first)) { return fragment(item.child); }
        children++;
        if ((op == "symbol" || op == "symbolCount") && "Elite." + kindOf(t, item.child) == key &&
            declName(t, item.child) == textOf(t, second.id, "value")) {
            if (matches == index) { found = item.child; }
            matches++;
        }
    }
    if (op == "[]") { return invalidSyntax("syntax index out of bounds"); }
    if (base.tag == "array") {
        if (property && op == "length") { return numberValue(t, at, children); }
        return invalidSyntax("unknown syntax array property: " + op);
    }
    if (property) {
        if (op == "parentKind") { return spelling(t, at, s.parentKind); }
        if (op == "parentField") { return spelling(t, at, s.parentField); }
        if (op == "kind") { return spelling(t, at, "Elite." + node.kind); }
        if (op == "childCount") { return numberValue(t, at, children); }
        if (op == "fieldCount") { return numberValue(t, at, count); }
        let file = s.files.getOr(node.span.file - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let location = locate(file, node.span.begin);
        if (op == "line") { return numberValue(t, at, location.line); }
        if (op == "column") { return numberValue(t, at, location.column); }
        return invalidSyntax("unknown Syntax property: " + op);
    }
    if (op == "sameTree" && n == 1 && first.tag == "Syntax") {
        return truth(t, at, astPrint(t, base.id) == astPrint(t, first.id));
    }
    if (op == "fieldName") { return invalidSyntax("syntax field index out of bounds"); }
    if (first.tag == "Syntax" || kindOf(t, first.id) != "StringLiteral") {
        return invalidSyntax("expected constant String for Syntax." + op);
    }
    if (op == "symbol" || op == "symbolCount") {
        if (!startsWith(key, "Elite.")) { return invalidSyntax("expected named syntax kind"); }
        let kind = view(key)[6:len(key)].toString();
        let schema = nodeSchema(t, kind);
        if (view(schema).find("|name:Identifier!|") < 0) { return invalidSyntax("expected named syntax kind"); }
        if (kindOf(t, second.id) != "StringLiteral" || second.tag == "Syntax") {
            return invalidSyntax("expected syntax symbol name");
        }
        if (op == "symbolCount" && n == 2) { return numberValue(t, at, matches); }
        if (op == "symbol" && found > 0 && (n == 3 || (n == 2 && matches == 1))) { return fragment(found); }
        return invalidSyntax("missing or ambiguous syntax symbol");
    }
    if (op == "hasField" && n == 1) { return truth(t, at, spec.next > 0); }
    if (spec.next == 0) { return invalidSyntax("unknown syntax field: " + key); }
    if (op == "fieldSize" && n == 1) { return numberValue(t, at, size); }
    let target = "child";
    if (spec.target == "Text") { target = "text"; }
    if (spec.target == "Integer") { target = "integer"; }
    if (spec.target == "Reference") { target = "reference"; }
    if (op == "fieldType" && n == 1) { return spelling(t, at, target); }
    if (op == "fieldCard" && n == 1) { return spelling(t, at, syntaxFieldCardName(spec.count)); }
    if (op == "fieldTarget" && n == 1) { return spelling(t, at, syntaxFieldTargetName(spec.target)); }
    if (op == "fieldMatch" && n == 1) { return spelling(t, at, syntaxFieldMatchName(spec.target)); }
    let slot = astGet(t, base.id, key, index);
    if (op == "text" && n == 1 && size == 1 && target == op) { return spelling(t, at, slot.text); }
    if (op == "integer" && n == 1 && size == 1 && target == op) {
        return scalar(t, at, "IntLiteral", astInteger("value", slot.number));
    }
    if (target != "child") { return invalidSyntax("incompatible syntax field: " + key); }
    let fields = makeAstValues();
    if (op == "sortedByName" && n == 1 && (spec.count == "*" || spec.count == "+")) {
        return sortedSyntax(t, base.id, key);
    }
    if (op == "children" && n == 1) {
        for (let i = 0; i < size; i++) {
            let item = astGet(t, base.id, key, i);
            fields.push(astChild("items", item.child));
        }
        return built(astMake(t, "Sequence", node.span, fields), "Syntax");
    }
    if (op != "appendChild" && (index < 0 || index >= size)) {
        return invalidSyntax("syntax child index out of bounds: " + key);
    }
    if (op == "child" && n <= 2) { return fragment(slot.child); }
    if (!((op == "withoutChild" && n <= 2) ||
          (second.tag == "Syntax" && ((op == "appendChild" && n == 2) || (op == "withChild" && n <= 3))))) {
        return invalidSyntax("invalid Syntax operation: " + op);
    }
    let seen = 0;
    for (let i = 0; i <= node.count; i++) {
        if (i == insertion && op == "appendChild") { fields.push(astChild(key, second.id)); }
        if (i == node.count) { break; }
        let item = astAt(t, base.id, i);
        if (item.field == key) {
            let replace = seen == index && op != "appendChild";
            seen++;
            if (replace) {
                if (op == "withChild") { fields.push(astChild(key, second.id)); }
                continue;
            }
        }
        fields.push(item);
    }
    return built(astRebuild(t, base.id, fields), "Syntax");
}

@private func bindingIndex(s: Expansion, name: String) -> Int {
    for (let i = s.locals.size() - 1; i >= 0; i--) {
        let entry = s.locals.getOr(i, FragmentBinding("", plain(0)));
        if (entry.name == name) { return i; }
    }
    return -1;
}

@private func syntaxType(t: AstTree, id: Int) -> String {
    if (kindOf(t, id) == "NamedType" && textOf(t, id, "name") == "Syntax") { return "Syntax"; }
    if (kindOf(t, id) == "ArrayType" && textOf(t, childOf(t, id, "element"), "name") == "Syntax") {
        return "array";
    }
    return "";
}

@private func compatible(t: AstTree, ty: Int, value: FragmentValue) -> Bool {
    let tag = syntaxType(t, ty);
    if (ty == 0) { return true; }
    if (tag == "") { return value.tag != "Syntax" && value.tag != "array"; }
    if (tag != value.tag) { return false; }
    if (tag != "array") { return true; }
    let node = astNode(t, value.id);
    return indexValue(t, plain(childOf(t, ty, "size"))) == node.count;
}

@private func generator(s: Expansion, id: Int) -> Bool {
    let t = s.tree;
    if (kindOf(t, id) != "FunctionDecl") { return false; }
    if (annotation(t, id, "result") == "Type" && hasModifier(t, id, "comptime")) {
        // Record-producing type factories belong to the typed evaluator.
        let body = childOf(t, id, "body");
        let block = astNode(t, body);
        for (let i = 0; i < block.count; i++) {
            if (kindOf(t, astAt(t, body, i).child) == "StructDecl") { return false; }
        }
        return true;
    }
    if (metaRecord(s, annotation(t, id, "result")) != 0 || syntaxType(t, childOf(t, id, "result")) != "") { return true; }
    let params = parameters(t, id);
    for (let i = 0; i < params.size(); i++) {
        if (metaRecord(s, annotation(t, params.getOr(i, 0), "type")) != 0 ||
            syntaxType(t, childOf(t, params.getOr(i, 0), "type")) != "") { return true; }
    }
    return false;
}

@private func invokeSyntax(s: Expansion, fn: Int, args: FragmentArgs) -> FragmentValue {
    let t = s.tree;
    if (s.depth >= 64) { return invalidSyntax("syntax generator recursion limit"); }
    let scope = Expansion(s.names, s.records, t, s.files, makeFragmentBindings(), s.generators, s.depth + 1, s.parentKind, s.parentField, s.rules);
    let params = parameters(t, fn);
    if (params.size() < args.size()) { return invalidSyntax("wrong syntax generator argument count"); }
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let arg = args.getOr(i, plain(0));
        if (i >= args.size()) {
            let fallback = childOf(t, param, "defaultValue");
            if (fallback == 0) { return invalidSyntax("wrong syntax generator argument count"); }
            arg = expandNode(scope, fallback, false);
            if (arg.error != "") { return arg; }
        }
        if (kindOf(t, arg.id) == "ListNode" && arg.tag == "") { arg = FragmentValue(arg.id, "values", ""); }
        if (!compatible(t, childOf(t, param, "type"), arg)) { return invalidSyntax("wrong syntax argument type"); }
        scope.locals.push(FragmentBinding(declName(t, param), arg));
    }
    let result = executeGenerator(scope, childOf(t, fn, "body"));
    if (result.error != "") { return result; }
    if (result.id == 0) { return invalidSyntax("missing syntax generator return"); }
    if (!compatible(t, childOf(t, fn, "result"), result)) { return invalidSyntax("wrong syntax return type"); }
    return result;
}

// Aggregate values use immutable Sequence nodes. Only declarations containing
// metadata are removed from the runtime program.
@private func metaRecord(s: Expansion, name: String) -> Int {
    for (let i = 0; i < s.records.size(); i++) {
        let decl = s.records.getOr(i, 0);
        if (declName(s.tree, decl) == name) { return decl; }
    }
    return 0;
}

@private func memberSlot(t: AstTree, decl: Int, key: String) -> Int {
    let body = childOf(t, decl, "body");
    let node = astNode(t, body);
    for (let i = 0; i < node.count; i++) {
        let field = astAt(t, body, i);
        if (declName(t, field.child) == key) { return i; }
    }
    return -1;
}

@private func packRecord(s: Expansion, site: Int, decl: Int, args: FragmentArgs) -> FragmentValue {
    let t = s.tree;
    let body = childOf(t, decl, "body");
    let node = astNode(t, body);
    if (node.count != args.size()) { return invalidSyntax("wrong metadata field count"); }
    let fields = makeAstValues();
    for (let i = 0; i < args.size(); i++) {
        let field = astAt(t, body, i);
        let value = args.getOr(i, plain(0));
        if (!compatible(t, childOf(t, field.child, "type"), value)) {
            return invalidSyntax("wrong metadata field type");
        }
        fields.push(astChild("items", value.id));
    }
    let call = astNode(t, site);
    return built(astMake(t, "Sequence", call.span, fields), declName(t, decl));
}

@private func readSlot(s: Expansion, base: FragmentValue, slot: Int) -> FragmentValue {
    let t = s.tree;
    let item = astAt(t, base.id, slot);
    if (item.child == 0) { return invalidSyntax("invalid compile-time member or index"); }
    if (base.tag == "array") { return fragment(item.child); }
    if (base.tag == "values") { return FragmentValue(item.child, "scalar", ""); }
    let decl = metaRecord(s, base.tag);
    let field = astAt(t, childOf(t, decl, "body"), slot);
    let ty = childOf(t, field.child, "type");
    let tag = syntaxType(t, ty);
    if (metaRecord(s, textOf(t, ty, "name")) != 0) { tag = textOf(t, ty, "name"); }
    if (tag == "") { tag = "scalar"; }
    if (textOf(t, ty, "name") == "Type") { tag = "Type"; }
    return FragmentValue(item.child, tag, "");
}

// Rebuild the path to the binding without mutating any earlier snapshot.
@private func updateBinding(s: Expansion, target: Int, next: FragmentValue) -> FragmentValue {
    let t = s.tree;
    let kind = kindOf(t, target);
    if (kind == "Identifier") {
        let name = textOf(t, target, "name");
        let pos = bindingIndex(s, name);
        let entry = s.locals.getOr(pos, FragmentBinding("", plain(0)));
        if (pos < 0 || entry.value.tag == "local") { return invalidSyntax("invalid compile-time target"); }
        if (entry.value.tag == "array" || entry.value.tag == "Syntax" || metaRecord(s, entry.value.tag) != 0) {
            if (entry.value.tag != next.tag) { return invalidSyntax("wrong syntax assignment type"); }
            let before = astNode(t, entry.value.id);
            let after = astNode(t, next.id);
            if (next.tag == "array" && before.count != after.count) { return invalidSyntax("wrong syntax array length"); }
        }
        s.locals.set(pos, FragmentBinding(name, next));
        return plain(0);
    }
    if (kind != "MemberExpr" && kind != "IndexExpr") { return invalidSyntax("invalid compile-time target"); }
    let object = childOf(t, target, "object");
    let base = expandNode(s, object, false);
    if (base.error != "") { return base; }
    let slot = -1;
    if (kind == "IndexExpr") {
        if (base.tag != "array" && base.tag != "values") { return invalidSyntax("expected compile-time array"); }
        let arg = expandNode(s, childOf(t, target, "indices"), false);
        if (arg.error != "") { return arg; }
        slot = indexValue(t, arg);
    } else {
        slot = memberSlot(t, metaRecord(s, base.tag), textOf(t, childOf(t, target, "member"), "name"));
    }
    let old = readSlot(s, base, slot);
    if (old.error != "") { return old; }
    if (old.tag != next.tag && !(old.tag == "scalar" && next.tag == "")) {
        return invalidSyntax("wrong compile-time element type");
    }
    let path = makeAstIds();
    path.push(slot);
    let updated = built(astReplace(t, base.id, path, astChild("items", next.id)), base.tag);
    if (updated.error != "") { return updated; }
    return updateBinding(s, object, updated);
}

@private func executeGenerator(s: Expansion, id: Int) -> FragmentValue {
    let t = s.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    if (kind == "ReturnStmt") { return expandNode(s, childOf(t, id, "value"), false); }
    if (kind == "Block") {
        let start = s.locals.size();
        let result = plain(0);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            result = executeGenerator(s, item.child);
            if (result.error != "" || result.id != 0 || result.tag != "") { break; }
        }
        while (s.locals.size() > start) { s.locals.removeAt(s.locals.size() - 1); }
        return result;
    }
    if (kind == "IfStmt" || kind == "WhileStmt" || kind == "ForStmt") {
        let start = s.locals.size();
        if (kind == "ForStmt") {
            let init = executeGenerator(s, childOf(t, id, "init"));
            if (init.error != "") { return init; }
        }
        for (let i = 0; i < 10000; i++) {
            let test = expandNode(s, childOf(t, id, "condition"), false);
            if (test.error != "") { return test; }
            if (kindOf(t, test.id) != "BoolLiteral") { return invalidSyntax("expected compile-time condition"); }
            let flag = astGet(t, test.id, "value");
            if (kind == "IfStmt") {
                let branch = "thenBranch";
                if (flag.number == 0) { branch = "elseBranch"; }
                let selected = childOf(t, id, branch);
                if (selected == 0) { return plain(0); }
                return executeGenerator(s, selected);
            }
            if (flag.number == 0) {
                while (s.locals.size() > start) { s.locals.removeAt(s.locals.size() - 1); }
                return plain(0);
            }
            let result = executeGenerator(s, childOf(t, id, "body"));
            if (result.error != "" || result.id != 0) { return result; }
            if (result.tag == "BreakStmt") {
                while (s.locals.size() > start) { s.locals.removeAt(s.locals.size() - 1); }
                return plain(0);
            }
            if (kind == "ForStmt") {
                let step = executeGenerator(s, childOf(t, id, "step"));
                if (step.error != "") { return step; }
            }
        }
        return invalidSyntax("syntax generator loop limit");
    }
    if (kind == "ExprStmt") { return executeGenerator(s, childOf(t, id, "expression")); }
    if (kind == "BreakStmt" || kind == "ContinueStmt") { return FragmentValue(0, kind, ""); }
    if (kind == "PostfixExpr") {
        let target = childOf(t, id, "operand");
        let current = expandNode(s, target, false);
        if (current.error != "") { return current; }
        let number = indexValue(t, current);
        if (number < 0 || number == 2147483647) { return invalidSyntax("invalid compile-time counter"); }
        if (textOf(t, id, "op") == "--") { number = number - 2; }
        return updateBinding(s, target, numberValue(t, id, number + 1));
    }
    if (kind == "AssignExpr" && textOf(t, id, "op") == "=") {
        let value = expandNode(s, childOf(t, id, "value"), false);
        if (value.error != "") { return value; }
        return updateBinding(s, childOf(t, id, "target"), value);
    }
    let result = expandNode(s, id, false);
    if (result.error != "") { return result; }
    if (result.id != 0) { return invalidSyntax("unsupported syntax generator statement"); }
    return result;
}

// Fold only expressions depending on syntax queries or evaluated in a generator.
@private func foldQuery(t: AstTree, id: Int) -> FragmentValue {
    let left = childOf(t, id, "left");
    let right = childOf(t, id, "right");
    let kind = kindOf(t, left);
    let op = textOf(t, id, "op");
    if (kind != kindOf(t, right)) { return plain(id); }
    if (kind == "StringLiteral" || kind == "BoolLiteral" || kind == "IntLiteral") {
        let a = astGet(t, left, "value");
        let b = astGet(t, right, "value");
        let equal = a.text == b.text && a.number == b.number;
        if (op == "==" || op == "!=") { return truth(t, id, equal == (op == "==")); }
        if (kind == "StringLiteral" && op == "+") { return spelling(t, id, a.text + b.text); }
        if (kind == "BoolLiteral") {
            if (op == "&&") { return truth(t, id, a.number != 0 && b.number != 0); }
            if (op == "||") { return truth(t, id, a.number != 0 || b.number != 0); }
        }
        if (kind == "IntLiteral") {
            if (op == "<=") { return truth(t, id, a.number <= b.number); }
            if (op == ">=") { return truth(t, id, a.number >= b.number); }
            if (op == "<") { return truth(t, id, a.number < b.number); }
            if (op == ">") { return truth(t, id, a.number > b.number); }
        }
        if (kind == "IntLiteral" && a.number >= 0 && a.number <= 2147483647 &&
            b.number >= 0 && b.number <= 2147483647) {
            if (op == "+" && a.number + b.number <= 2147483647) { return numberValue(t, id, Int(a.number + b.number)); }
            if (op == "-" && a.number >= b.number) { return numberValue(t, id, Int(a.number - b.number)); }
            if (op == "*" && a.number * b.number <= 2147483647) { return numberValue(t, id, Int(a.number * b.number)); }
        }
    }
    return plain(id);
}

// Each insertion has distinct node IDs for the checker's per-use tables.
@private func insertFragment(s: Expansion, id: Int, unit: Int = 0) -> FragmentValue {
    let t = s.tree;
    let node = astNode(t, id);
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag == "Child") {
            let copy = insertFragment(s, item.child, unit);
            if (copy.error != "") { return copy; }
            item = astChild(item.field, copy.id);
        }
        fields.push(item);
    }
    // Quoted declarations from a syntax rule belong to its importing unit.
    // Preserve the spans of all nodes that came from the user's own source.
    if (unit != 0 && node.span.file != unit) {
        return built(astMake(t, node.kind, AstSpan(unit, 0, 0), fields), "");
    }
    let result = built(astRebuild(t, id, fields), "");
    if (s.names.captures.contains(id)) { s.names.captures.put(result.id, s.names.captures.getOr(id, 0)); }
    return result;
}

@private func expandNode(s: Expansion, id: Int, quoted: Bool) -> FragmentValue {
    let value = expandInner(s, id, quoted);
    if (value.error != "" && value.id == 0) { return FragmentValue(id, "", value.error); }
    return value;
}

@private func lookupGenerator(s: Expansion, callee: Int) -> Int {
    let t = s.tree;
    let name = callName(t, callee);
    let unit = fileOf(t, callee);
    let found = 0;
    for (let i = 0; i < s.generators.size(); i++) {
        let fn = s.generators.getOr(i, 0);
        let owner = fileOf(t, fn);
        let declared = declName(t, fn);
        if (owner == unit && name == declared) { return fn; }
        let key = toString(unit) + ":" + toString(owner);
        if (!s.names.imports.contains(key) || s.names.hidden.contains(fn) || hasModifier(t, fn, "private")) { continue; }
        let qualifier = s.names.imports.getOr(key, "");
        if (name == declared || name == qualifier + "." + declared) {
            if (found != 0) { return -1; }
            found = fn;
        }
    }
    return found;
}

@private func generatorCall(s: Expansion, id: Int, fn: Int) -> FragmentValue {
    let t = s.tree;
    let isMacro = kindOf(t, id) == "MacroCall";
    let params = parameters(t, fn);
    let args = makeFragmentArgs();
    let call = astNode(t, id);
    for (let i = 0; i < call.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "callee") { continue; }
        let param = params.getOr(args.size(), 0);
        let quoteArg = isMacro && syntaxType(t, childOf(t, param, "type")) == "Syntax";
        let arg = expandNode(s, item.child, quoteArg);
        if (arg.error != "") { return arg; }
        if (quoteArg) { arg = fragment(arg.id); }
        if (kindOf(t, arg.id) == "BinaryExpr" && arg.tag == "") { arg = foldQuery(t, arg.id); }
        args.push(arg);
    }
    let result = invokeSyntax(s, fn, args);
    if (isMacro && result.error == "" && result.tag == "Syntax") { return insertFragment(s, result.id); }
    return result;
}

@private func expandInner(s: Expansion, id: Int, quoted: Bool) -> FragmentValue {
    let t = s.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    if (!quoted && (kind == "CallExpr" || kind == "MacroCall")) {
        let fn = lookupGenerator(s, childOf(t, id, "callee"));
        if (fn < 0) { return invalidSyntax("ambiguous syntax generator"); }
        if (fn > 0) { return generatorCall(s, id, fn); }
    }
    if (kind == "SpliceExpr") {
        let expr = childOf(t, id, "expression");
        // A scalar parameter may have a different value at every call site.
        // Keep the demand on its expression until overloads are resolved.
        if (!quoted && s.depth == 0 && !s.rules && kindOf(t, expr) == "CallExpr" &&
            callName(t, childOf(t, expr, "callee")) == "literal" && astNode(t, expr).count == 2 &&
            lookupGenerator(s, childOf(t, expr, "callee")) == 0) {
            let arg = expandNode(s, childOf(t, expr, "arguments"), false);
            if (arg.error != "") { return arg; }
            if (arg.tag == "" && !endsWith(kindOf(t, arg.id), "Literal")) {
                s.names.literalDemands.add(arg.id);
                return plain(arg.id);
            }
        }
        let value = expandNode(s, expr, false);
        if (value.error != "") { return value; }
        // Preserve the demand until the callee and its argument types are bound.
        if (!quoted && !s.rules && s.depth == 0 && value.tag == "" && kindOf(t, value.id) == "CallExpr") {
            let parts = makeAstValues();
            parts.push(astChild("expression", value.id));
            return built(astMake(t, kind, node.span, parts), "");
        }
        if (value.tag != "Syntax") { return invalidSyntax("splice expects Syntax"); }
        if (quoted) { return plain(value.id); }
        return insertFragment(s, value.id);
    }
    if (!quoted && kind == "QuoteExpr") {
        let value = expandNode(s, childOf(t, id, "fragment"), true);
        if (value.error != "") { return value; }
        return fragment(value.id);
    }
    if (!quoted && kind == "ApplyType") {
        for (let i = 0; i < s.generators.size(); i++) {
            let fn = s.generators.getOr(i, 0);
            if (fileOf(t, fn) != node.span.file || declName(t, fn) != textOf(t, id, "name") ||
                annotation(t, fn, "result") != "Type") { continue; }
            let args = makeFragmentArgs();
            for (let j = 0; j < node.count; j++) {
                let item = astAt(t, id, j);
                if (item.field == "arguments") { args.push(FragmentValue(item.child, "Type", "")); }
            }
            let result = invokeSyntax(s, fn, args);
            if (result.error != "") { return result; }
            if (result.tag != "Type") { return invalidSyntax("expected compile-time type"); }
            return plain(result.id);
        }
    }
    if (!quoted && kind == "NamedType") {
        let pos = bindingIndex(s, textOf(t, id, "name"));
        let entry = s.locals.getOr(pos, FragmentBinding("", plain(0)));
        if (entry.value.tag == "Type") {
            let fields = makeAstValues();
            fields.push(astText("name", textOf(t, entry.value.id, "name")));
            return built(astRebuild(t, id, fields), "");
        }
    }
    if (kind == "Identifier") {
        let index = bindingIndex(s, textOf(t, id, "name"));
        if (index < 0) { return plain(id); }
        let entry = s.locals.getOr(index, FragmentBinding("", plain(0)));
        if (entry.value.tag == "local") {
            if (quoted) { s.names.captures.put(id, entry.value.id); }
            return plain(id);
        }
        if (quoted || entry.value.id == 0) { return plain(id); }
        return entry.value;
    }
    if (kind == "ExprStmt") {
        let expr = childOf(t, id, "expression");
        if (kindOf(t, expr) == "SpliceExpr" || (!quoted && kindOf(t, expr) == "MacroCall")) {
            let value = expandNode(s, expr, false);
            if (value.error != "") { return value; }
            let inserted = astNode(t, value.id);
            if (inserted.category == "Stmt") { return value; }
            let one = makeAstValues();
            one.push(astChild("expression", value.id));
            return built(astRebuild(t, id, one), "");
        }
        // Only generator execution can rebind metadata. Runtime assignments
        // must never mutate the expander's environment while visiting a branch.
        if (!quoted && kindOf(t, expr) == "AssignExpr") {
            let target = childOf(t, expr, "target");
            while (kindOf(t, target) == "IndexExpr" || kindOf(t, target) == "MemberExpr") {
                target = childOf(t, target, "object");
            }
            let name = textOf(t, target, "name");
            let pos = bindingIndex(s, name);
            let old = s.locals.getOr(pos, FragmentBinding("", plain(0)));
            if (old.value.id != 0 && old.value.tag != "local") { return invalidSyntax("Not writable: " + name); }
        }
    }
    let start = s.locals.size();
    let fields = makeAstValues();
    let args = makeFragmentArgs();
    let base = plain(0);
    let changed = false;
    let member = id;
    if (kind == "CallExpr") { member = childOf(t, id, "callee"); }
    let method = kind == "CallExpr" && kindOf(t, member) == "MemberExpr";
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag != "Child" || (!quoted && (item.field == "name" || item.field == "member"))) {
            fields.push(item);
            continue;
        }
        if (!quoted && kind == "Program" && kindOf(t, item.child) == "StructDecl" &&
            metaRecord(s, declName(t, item.child)) == item.child) { changed = true; continue; }
        if (!quoted && kind == "Program" && generator(s, item.child)) { changed = true; continue; }
        let child = item.child;
        if (!quoted && method && item.field == "callee") { child = childOf(t, member, "object"); }
        let value = expandNode(s, child, quoted);
        if (value.error != "") { return value; }
        if (!quoted) {
            if (item.field == "initializer" && (kind == "VarDecl" || kind == "ConstDecl")) {
                if (!compatible(t, childOf(t, id, "type"), value)) { return invalidSyntax("wrong syntax initializer type"); }
                if (value.tag == "Syntax" || value.tag == "array" || value.tag == "values" ||
                    value.tag == "Type" || metaRecord(s, value.tag) != 0 || s.depth > 0 ||
                    (value.tag == "scalar" && childOf(t, id, "type") == 0)) {
                    s.locals.push(FragmentBinding(declName(t, id), value));
                    return plain(0);
                }

            }
            if (item.field == "object" || (method && item.field == "callee")) { base = value; }
            else if (item.field == "arguments" || item.field == "indices" || kind == "ListNode") {
                args.push(value);
            } else if (value.tag == "Syntax" || value.tag == "array") {
                return invalidSyntax("Syntax requires a compile-time operation or splice");
            }
            if (method && item.field == "callee" && value.id != child && value.tag != "Syntax" && value.tag != "array") {
                let parts = makeAstValues();
                parts.push(astChild("object", value.id));
                parts.push(astChild("member", childOf(t, member, "member")));
                value = built(astRebuild(t, member, parts), "");
                if (value.error != "") { return value; }
                child = member;
            }
        }
        if (value.id != child) { changed = true; item = astChild(item.field, value.id); }
        if (value.id != 0) { fields.push(item); }
    }
    if (kind == "VarDecl" || kind == "ConstDecl" || kind == "Parameter") {
        let decl = plain(id);
        if (changed) { decl = built(astRebuild(t, id, fields), ""); }
        if (decl.error != "") { return decl; }
        let binding = FragmentValue(decl.id, "local", "");
        if (quoted) { binding = plain(0); }
        s.locals.push(FragmentBinding(declName(t, id), binding));
        return decl;
    }
    if (kind == "Block" || kind == "FunctionDecl" || kind == "Program" || kind == "LambdaExpr") {
        while (s.locals.size() > start) { s.locals.removeAt(s.locals.size() - 1); }
    }
    if (!quoted && base.tag == "values") {
        if (kind == "MemberExpr" && textOf(t, childOf(t, member, "member"), "name") == "length") {
            let list = astNode(t, base.id);
            return numberValue(t, id, list.count);
        }
        return readSlot(s, base, indexValue(t, args.getOr(0, plain(0))));
    }
    if (!quoted && base.tag != "" && metaRecord(s, base.tag) != 0) {
        let key = textOf(t, childOf(t, member, "member"), "name");
        return readSlot(s, base, memberSlot(t, metaRecord(s, base.tag), key));
    }
    if (!quoted && (base.tag == "Syntax" || base.tag == "array")) {
        let op = textOf(t, childOf(t, member, "member"), "name");
        if (kind == "IndexExpr") { op = "[]"; }
        return inspectSyntax(s, id, base, op, args, kind == "MemberExpr");
    }
    if (!quoted && kind == "CallExpr" && !method) {
        let name = callName(t, member);
        let record = metaRecord(s, name);
        if (record != 0) { return packRecord(s, id, record, args); }
        if (name == "sizeOf" && args.size() == 1) {
            let arg = args.getOr(0, plain(0));
            let width = numericWidth(canonicalType(textOf(t, arg.id, "name")));
            if (width > 0) { return numberValue(t, id, width / 8); }
        }
        if (name == "eval" && args.size() == 1 && changed) {
            let arg = args.getOr(0, plain(0));
            if (arg.tag == "scalar") { return arg; }
        }
        if (name == "eval" && args.size() == 1 && kindOf(t, childOf(t, id, "arguments")) == "SpliceExpr") {
            let value = args.getOr(0, plain(0));
            if (kindOf(t, value.id) == "BlockExpr") {
                let blockId = childOf(t, value.id, "body");
                let block = astNode(t, blockId);
                let scope = Expansion(s.names, s.records, t, s.files, makeFragmentBindings(), s.generators, s.depth + 1, "", "", s.rules);
                for (let j = 0; j < block.count; j++) {
                    let stmt = astAt(t, blockId, j);
                    let step = expandNode(scope, stmt.child, false);
                    if (step.error != "") { return step; }
                    if (step.id != 0) { return invalidSyntax("unsupported eval statement"); }
                }
                value = expandNode(scope, childOf(t, value.id, "result"), false);
            }
            if (endsWith(kindOf(t, value.id), "Literal")) { return value; }
            return invalidSyntax("expected constant eval result");
        }
        if (catalogResult(name) != "" && !declaredFunction(t, name)) {
            let query = makeCatalogArgs();
            let ready = true;
            for (let i = 0; i < args.size(); i++) {
                let arg = args.getOr(i, plain(0));
                let kind = kindOf(t, arg.id);
                if (kind == "StringLiteral" && arg.tag != "Syntax") {
                    query.push(CatalogArg("String", textOf(t, arg.id, "value"), 0));
                } else if (kind == "IntLiteral" && arg.tag != "Syntax") {
                    query.push(CatalogArg("Int", "", Int(astGet(t, arg.id, "value").number)));
                } else { ready = false; }
            }
            if (ready) {
                let value = catalogQuery(name, query);
                if (value.error != "") { return invalidSyntax(value.error); }
                if (value.kind == "String") { return spelling(t, id, value.text); }
                if (value.kind == "Bool") { return truth(t, id, value.number != 0); }
                return numberValue(t, id, value.number);
            }
        }
        if (s.rules && (name == "syntaxIdentifier" || name == "syntaxFresh")) {
            let arg = args.getOr(0, plain(0));
            let label = textOf(t, arg.id, "value");
            if (args.size() != 1 || kindOf(t, arg.id) != "StringLiteral" || label == "") {
                return invalidSyntax("Expected a nonempty identifier");
            }
            // The syntax arena is append-only, so each fresh name is distinct.
            if (name == "syntaxFresh") { label = "$" + label + "$" + toString(t.nodes.size()); }
            let parts = makeAstValues();
            parts.push(astText("name", label));
            return built(astMake(t, "Identifier", node.span, parts), "Syntax");
        }
        if (name == "syntaxError" && args.size() == 1 && s.depth > 0) {
            let arg = args.getOr(0, plain(0));
            let message = textOf(t, arg.id, "value");
            if (message == "") { message = "syntaxError expects a nonempty constant String"; }
            return invalidSyntax(message);
        }
        if (name == "literal" && args.size() == 1) {
            let arg = args.getOr(0, plain(0));
            if (endsWith(kindOf(t, arg.id), "Literal")) { return fragment(arg.id); }
        }
    }
    let syntaxItems = 0;
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, plain(0));
        if (arg.tag == "array") { return invalidSyntax("unexpected syntax array"); }
        if (arg.tag == "Syntax") { syntaxItems++; }
    }
    if (syntaxItems > 0) {
        if (kind == "ListNode" && syntaxItems == args.size()) {
            return built(astMake(t, "Sequence", node.span, fields), "array");
        }
        return invalidSyntax("unexpected Syntax argument");
    }
    if (!quoted && s.depth > 0 && kind == "UnaryExpr" && textOf(t, id, "op") == "!") {
        let expr = built(astRebuild(t, id, fields), "");
        if (expr.error != "") { return expr; }
        let operand = childOf(t, expr.id, "operand");
        if (kindOf(t, operand) == "BoolLiteral") { return truth(t, id, astGet(t, operand, "value").number == 0); }
    }
    if (!quoted && s.depth > 0 && kind == "UnaryExpr" && textOf(t, id, "op") == "-") {
        let operand = childOf(t, id, "operand");
        if (kindOf(t, operand) == "IntLiteral") {
            let value = astGet(t, operand, "value");
            if (value.number <= 2147483647) { return numberValue(t, id, -Int(value.number)); }
        }
    }
    if (!quoted && kind == "BinaryExpr" && (changed || s.depth > 0)) {
        let expr = plain(id);
        if (changed) { expr = built(astRebuild(t, id, fields), ""); }
        if (expr.error != "") { return expr; }
        return foldQuery(t, expr.id);
    }
    if (changed) { return built(astRebuild(t, id, fields), ""); }
    return plain(id);
}

// Declaration producers run first. Module producers see their complete output
// even when a request occurs before the declaration it inspects.
@private func expandDeclarations(s: Expansion, root: Int, phase: String) -> AstResult {
    let t = s.tree;
    let node = astNode(t, root);
    let fields = makeAstValues();
    let changed = false;
    for (let i = 0; i < node.count; i++) {
        let stmt = astAt(t, root, i);
        let id = stmt.child;
        if (kindOf(t, id) != "ExpansionDecl" || textOf(t, id, "scope") != phase) {
            fields.push(stmt);
            continue;
        }
        changed = true;
        let fn = lookupGenerator(s, childOf(t, id, "callee"));
        if (fn <= 0) { return AstResult(0, "missing or ambiguous declaration generator"); }
        let args = makeFragmentArgs();
        if (phase == "module") { args.push(fragment(root)); }
        let request = astNode(t, id);
        for (let j = 0; j < request.count; j++) {
            let arg = astAt(t, id, j);
            if (arg.field == "arguments") { args.push(fragment(arg.child)); }
        }
        let result = invokeSyntax(s, fn, args);
        if (result.error != "") { return AstResult(0, result.error); }
        let block = astNode(t, result.id);
        if (result.tag != "Syntax" || block.kind != "Block") { return AstResult(0, "expected declaration block"); }
        for (let j = 0; j < block.count; j++) {
            let item = astAt(t, result.id, j);
            let decl = astNode(t, item.child);
            if (decl.category != "Decl") { return AstResult(0, "expected generated declaration"); }
            let copy = insertFragment(s, item.child, fileOf(t, root));
            if (copy.error != "") { return AstResult(0, copy.error); }
            fields.push(astChild("statements", copy.id));
        }
    }
    if (!changed) { return AstResult(root, ""); }
    return astRebuild(t, root, fields);
}

// A syntax extension runs its own expand(Syntax) entry point. Its helper
// functions and privileged identifier constructors never enter user scope.
func expandRules(a: Analysis, root: Int, rules: Int, files: SourceFiles) -> AstResult {
    let t = a.tree;
    let s = Expansion(a.names, makeSymbols(), t, files, makeFragmentBindings(), makeSymbols(), 0, "", "", true);
    let module = astNode(t, rules);
    let entry = 0;
    for (let i = 0; i < module.count; i++) {
        let stmt = astAt(t, rules, i);
        if (!generator(s, stmt.child)) { return AstResult(0, "expected syntax rule function"); }
        s.generators.push(stmt.child);
        if (fileOf(t, stmt.child) == module.span.file && declName(t, stmt.child) == "expand") {
            if (entry != 0) { return AstResult(0, "duplicate syntax rule entry"); }
            entry = stmt.child;
        }
    }
    if (entry == 0) { return AstResult(0, "missing syntax rule entry"); }
    let params = parameters(t, entry);
    if (params.size() != 1 || syntaxType(t, childOf(t, params.getOr(0, 0), "type")) != "Syntax" ||
        syntaxType(t, childOf(t, entry, "result")) != "Syntax") {
        return AstResult(0, "expected expand(Syntax) -> Syntax");
    }
    let args = makeFragmentArgs();
    args.push(fragment(root));
    let result = invokeSyntax(s, entry, args);
    if (result.error != "") { return AstResult(0, result.error); }
    if (result.id == root) { return AstResult(root, ""); }
    let block = astNode(t, result.id);
    if (result.tag != "Syntax" || (block.kind != "Block" && block.kind != "Program")) {
        return AstResult(0, "expected syntax rule to return a block or program");
    }
    let fields = makeAstValues();
    for (let i = 0; i < block.count; i++) {
        let item = astAt(t, result.id, i);
        let copy = insertFragment(s, item.child, fileOf(t, root));
        if (copy.error != "") { return AstResult(0, copy.error); }
        fields.push(astChild("statements", copy.id));
    }
    return astRebuild(t, root, fields);
}

func expandSyntax(a: Analysis, root: Int, files: SourceFiles) -> AstResult {
    let t = a.tree;
    let s = Expansion(a.names, a.names.syntaxRecords, t, files, makeFragmentBindings(), a.names.generators, 0, "", "", false);
    let program = astNode(t, root);
    for (let i = 0; i < program.count; i++) {
        let stmt = astAt(t, root, i);
        if (kindOf(t, stmt.child) != "StructDecl") { continue; }
        let body = childOf(t, stmt.child, "body");
        let fields = astNode(t, body);
        for (let j = 0; j < fields.count; j++) {
            let field = astAt(t, body, j);
            if (syntaxType(t, childOf(t, field.child, "type")) != "" ||
                metaRecord(s, annotation(t, field.child, "type")) != 0) {
                s.records.push(stmt.child);
                break;
            }
        }
    }
    for (let i = 0; i < program.count; i++) {
        let stmt = astAt(t, root, i);
        if (generator(s, stmt.child)) { s.generators.push(stmt.child); }
    }
    // AST nodes are allocated in source-unit order, children before parents.
    if (s.generators.size() == 0 && s.records.size() == 0) {
        let needed = false;
        for (let i = root; i > 0; i--) {
            let node = astNode(t, i);
            if (node.span.file != program.span.file) { break; }
            if (node.kind == "QuoteExpr" || node.kind == "SpliceExpr" || node.kind == "ExpansionDecl") { needed = true; break; }
            if (node.kind == "CallExpr" && catalogResult(callName(t, childOf(t, i, "callee"))) != "") {
                needed = true;
                break;
            }
        }
        if (!needed) { return AstResult(root, ""); }
    }
    let first = expandDeclarations(s, root, "declarations");
    if (first.error != "") { return first; }
    let second = expandDeclarations(s, first.id, "module");
    if (second.error != "") { return second; }
    let result = expandNode(s, second.id, false);
    if (result.error != "") {
        let site = astNode(t, result.id);
        let file = files.getOr(site.span.file - 1, SourceFile("", "", 0, makeLineStarts(), false));
        return AstResult(0, formatLocation(file, locate(file, site.span.begin)) + ": " + result.error);
    }
    return AstResult(result.id, "");
}
