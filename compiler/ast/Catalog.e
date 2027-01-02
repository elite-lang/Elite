import compiler.ast.Schema;
import compiler.ast.IrSchema;
import compiler.ast.Tree;
import std.strings;

// Public catalog names follow Stage 0. Syntax kinds keep the Elite. prefix.
struct CatalogArg { let kind: String; let text: String; let number: Int; }
struct CatalogValue { let kind: String; let text: String; let number: Int; let error: String; }
specialize CatalogArgs = std.Vector(CatalogArg);

func catalogResult(name: String) -> String {
    if (name == "syntaxKindCount" || name == "syntaxFieldCount" ||
        name == "irKindCount" || name == "irFieldCount") { return "Int"; }
    if (name == "syntaxHasKind" || name == "irHasKind") { return "Bool"; }
    if (name == "syntaxKind" || name == "syntaxFieldName" || name == "syntaxFieldType" ||
        name == "syntaxFieldCard" || name == "syntaxFieldTarget" || name == "syntaxFieldMatch" ||
        name == "irKind" || name == "irFieldName") { return "String"; }
    return "";
}

func catalogArity(name: String) -> Int {
    if (name == "syntaxKindCount" || name == "irKindCount") { return 0; }
    if (name == "syntaxKind" || name == "syntaxHasKind" || name == "syntaxFieldCount" ||
        name == "irKind" || name == "irHasKind" || name == "irFieldCount") { return 1; }
    if (catalogResult(name) != "") { return 2; }
    return -1;
}

func catalogArgType(name: String, index: Int) -> String {
    if (name == "syntaxKind" || name == "irKind") { return "Int"; }
    if ((name == "syntaxFieldName" || name == "irFieldName") && index == 1) { return "Int"; }
    return "String";
}

@private func catalogError(message: String) -> CatalogValue {
    return CatalogValue("error", message, 0, message);
}

@private func catalogText(value: String) -> CatalogValue {
    return CatalogValue("String", value, 0, "");
}

@private func catalogInt(value: Int) -> CatalogValue {
    return CatalogValue("Int", "", value, "");
}

@private func catalogBool(value: Bool) -> CatalogValue {
    if (value) { return CatalogValue("Bool", "", 1, ""); }
    return CatalogValue("Bool", "", 0, "");
}

@private func syntaxBare(kind: String) -> String {
    if (!startsWith(kind, "Elite.") || len(kind) <= 6) { return ""; }
    return kind[6:len(kind)];
}

@private func syntaxRule(kind: String) -> String {
    let bare = syntaxBare(kind);
    if (bare == "") { return ""; }
    return astSchema(bare);
}

@private func fieldCountOf(rule: String) -> Int {
    let viewRule = view(rule);
    let pos = viewRule.find("|") + 1;
    let count = 0;
    while (pos < viewRule.size()) {
        pos = astRule(viewRule, pos).next;
        count++;
    }
    return count;
}

@private func fieldAt(rule: String, index: Int) -> AstRule {
    let viewRule = view(rule);
    let pos = viewRule.find("|") + 1;
    let count = 0;
    while (pos < viewRule.size()) {
        let field = astRule(viewRule, pos);
        if (count == index) { return field; }
        pos = field.next;
        count++;
    }
    return AstRule("", "", "", 0);
}

@private func fieldNamed(rule: String, key: String) -> AstRule {
    let viewRule = view(rule);
    let pos = viewRule.find("|") + 1;
    while (pos < viewRule.size()) {
        let field = astRule(viewRule, pos);
        if (field.field == key) { return field; }
        pos = field.next;
    }
    return AstRule("", "", "", 0);
}

func syntaxFieldTypeName(target: String) -> String {
    if (target == "Text") { return "text"; }
    if (target == "Integer") { return "integer"; }
    if (target == "Reference") { return "reference"; }
    return "child";
}

func syntaxFieldCardName(count: String) -> String {
    if (count == "?") { return "optional"; }
    if (count == "*") { return "many"; }
    if (count == "+") { return "oneOrMore"; }
    return "one";
}

func syntaxFieldTargetName(target: String) -> String {
    if (target == "Text" || target == "Integer") { return ""; }
    if (target == "Reference") { return "Elite.Symbol"; }
    return "Elite." + target;
}

func syntaxFieldMatchName(target: String) -> String {
    if (target == "Syntax" || target == "Expr" || target == "Stmt" ||
        target == "Decl" || target == "TypeExpr" ||
        target == "Text" || target == "Integer" || target == "Reference") {
        return "category";
    }
    return "exactKind";
}

@private func irFieldCountOf(fields: String) -> Int {
    if (fields == "") { return 0; }
    let text = view(fields);
    let count = 0;
    let pos = 0;
    while (pos < text.size()) {
        let stop = text.find("|", pos);
        if (stop < 0) { break; }
        count++;
        pos = stop + 1;
    }
    return count;
}

@private func irFieldAt(fields: String, index: Int) -> String {
    let text = view(fields);
    let pos = 0;
    let count = 0;
    while (pos < text.size()) {
        let stop = text.find("|", pos);
        if (stop < 0) { break; }
        if (count == index) { return text.subview(pos, stop).toString(); }
        pos = stop + 1;
        count++;
    }
    return "";
}

@private func needString(args: CatalogArgs, index: Int, name: String) -> CatalogValue {
    let arg = args.getOr(index, CatalogArg("", "", 0));
    if (arg.kind != "String") { return catalogError(name + " expects a constant String"); }
    return CatalogValue("String", arg.text, 0, "");
}

@private func needIndex(args: CatalogArgs, index: Int, name: String) -> CatalogValue {
    let arg = args.getOr(index, CatalogArg("", "", 0));
    if (arg.kind != "Int" || arg.number < 0) {
        return catalogError(name + " expects a non-negative constant index");
    }
    return CatalogValue("Int", "", arg.number, "");
}

func catalogQuery(name: String, args: CatalogArgs) -> CatalogValue {
    let arity = catalogArity(name);
    if (arity < 0) { return catalogError("Unknown catalog query: " + name); }
    if (args.size() != arity) { return catalogError(name + " expects " + toString(arity) + " arguments"); }
    if (name == "syntaxKindCount") { return catalogInt(astKindCount()); }
    if (name == "irKindCount") { return catalogInt(irKindTotal()); }
    if (name == "syntaxKind" || name == "irKind") {
        let index = needIndex(args, 0, name);
        if (index.error != "") { return index; }
        if (name == "syntaxKind") {
            let kind = astKindAt(index.number);
            if (kind == "") { return catalogError("Syntax kind index out of bounds"); }
            return catalogText("Elite." + kind);
        }
        let kind = irKindName(index.number);
        if (kind == "") { return catalogError("IR kind index out of bounds"); }
        return catalogText(kind);
    }
    let kindArg = needString(args, 0, name);
    if (kindArg.error != "") { return kindArg; }
    let kind = kindArg.text;
    if (name == "syntaxHasKind") { return catalogBool(syntaxRule(kind) != ""); }
    if (name == "irHasKind") { return catalogBool(irKindKnown(kind)); }
    if (name == "syntaxFieldCount" || name == "syntaxFieldName" ||
        name == "syntaxFieldType" || name == "syntaxFieldCard" ||
        name == "syntaxFieldTarget" || name == "syntaxFieldMatch") {
        let rule = syntaxRule(kind);
        if (rule == "") { return catalogError("Unknown kind: " + kind); }
        if (name == "syntaxFieldCount") { return catalogInt(fieldCountOf(rule)); }
        if (name == "syntaxFieldName") {
            let index = needIndex(args, 1, name);
            if (index.error != "") { return index; }
            let field = fieldAt(rule, index.number);
            if (field.next == 0) { return catalogError("Syntax field index out of bounds"); }
            return catalogText(field.field);
        }
        let key = needString(args, 1, name);
        if (key.error != "") { return key; }
        let field = fieldNamed(rule, key.text);
        if (field.next == 0) { return catalogError(kind + ": unknown field " + key.text); }
        if (name == "syntaxFieldType") { return catalogText(syntaxFieldTypeName(field.target)); }
        if (name == "syntaxFieldCard") { return catalogText(syntaxFieldCardName(field.count)); }
        if (name == "syntaxFieldTarget") { return catalogText(syntaxFieldTargetName(field.target)); }
        return catalogText(syntaxFieldMatchName(field.target));
    }
    let fields = irFields(kind);
    if (fields == "" && !irKindKnown(kind)) { return catalogError("Unknown IR kind: " + kind); }
    if (name == "irFieldCount") { return catalogInt(irFieldCountOf(fields)); }
    let index = needIndex(args, 1, name);
    if (index.error != "") { return index; }
    if (index.number >= irFieldCountOf(fields)) { return catalogError("IR field index out of bounds"); }
    return catalogText(irFieldAt(fields, index.number));
}

@private func irKindKnown(kind: String) -> Bool {
    for (let i = 0; i < irKindTotal(); i++) {
        if (irKindName(i) == kind) { return true; }
    }
    return false;
}
