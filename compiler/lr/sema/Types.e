import compiler.lr.sema.Model;
import compiler.ast.Tree;
import std.strings;

func canonicalType(name: String) -> String {
    if (name == "Int32") { return "Int"; }
    if (name == "Float64") { return "Float"; }
    return name;
}

func width(name: String) -> Int {
    if (name == "Int8" || name == "UInt8") { return 8; }
    if (name == "Int16" || name == "UInt16") { return 16; }
    if (name == "Int" || name == "UInt32" || name == "Float32") { return 32; }
    if (name == "Int64" || name == "UInt64" || name == "Float") { return 64; }
    return 0;
}

func realType(name: String) -> Bool { return name == "Float" || name == "Float32"; }
func integerType(name: String) -> Bool { return width(name) > 0 && !realType(name); }
func primitive(name: String) -> Bool {
    return width(name) > 0 || name == "String" || name == "Void" || name == "Bool" || name == "Type";
}

func conversion(from: String, to: String, policy: Bool) -> Int {
    if (from == to) { return 0; }
    if (from == "null" && startsWith(to, "Ptr(")) { return 1; }
    if (!policy || width(from) == 0 || width(to) == 0) { return -1; }
    let diff = width(to) - width(from);
    if (realType(from) && !realType(to)) { return -1; }
    if (integerType(from) && realType(to)) {
        if ((to == "Float32" && width(from) <= 24) || (to == "Float" && width(from) <= 53)) {
            return 200 + width(to);
        }
        return -1;
    }
    if (startsWith(from, "U") == startsWith(to, "U")) { return diff; }
    if (startsWith(from, "U") && diff > 0) { return 100 + diff; }
    return -1;
}

func commonType(a: String, b: String, policy: Bool) -> String {
    if (a == b) { return a; }
    if (conversion(a, b, policy) >= 0) { return b; }
    if (conversion(b, a, policy) >= 0) { return a; }
    if (policy && integerType(a) && integerType(b)) {
        let types = ["Int16", "Int", "Int64"];
        for (let i = 0; i < len(types); i++) {
            let t = types[i];
            if (conversion(a, t, true) >= 0 && conversion(b, t, true) >= 0) { return t; }
        }
    }
    return "";
}

func literalFits(m: SemanticModel, id: Int, type: String) -> Bool {
    if (!integerType(type)) { return false; }
    let n = id;
    let negative = kindOf(m, n) == "UnaryExpr" && scalar(m, n, "op") == "-";
    if (negative) { n = child(m, n, "operand"); }
    if (kindOf(m, n) == "WideIntLiteral") {
        if (!negative) { return type == "UInt64"; }
        return type == "Int64" && scalar(m, n, "spelling") == "9223372036854775808";
    }
    if (kindOf(m, n) != "IntLiteral") { return false; }
    let v = astGet(m.tree, n, "value");
    let bits = width(type);
    if (startsWith(type, "U")) {
        if (negative && v.number != 0) { return false; }
    } else { bits--; }
    if (bits >= 63) { return true; }
    let limit = Int64(1);
    for (let i = 0; i < bits; i++) { limit *= Int64(2); }
    return v.number < limit || (negative && v.number == limit);
}

func isLiteral(m: SemanticModel, id: Int) -> Bool {
    let k = kindOf(m, id);
    if (k == "UnaryExpr" && scalar(m, id, "op") == "-") { k = kindOf(m, child(m, id, "operand")); }
    return k == "IntLiteral" || k == "WideIntLiteral";
}

func argumentCost(c: Context, id: Int, actual: String, expected: String) -> Int {
    if (isLiteral(c.model, id) && integerType(expected)) {
        if (!literalFits(c.model, id, expected)) { return -1; }
        if (actual == expected) { return 0; }
        return 1;
    }
    return conversion(actual, expected, c.policy);
}

// Type applications have balanced parentheses and comma-separated children.
// Lengths are atoms, so array shapes participate in structural unification.
func typeArgs(type: String) -> TypeNames {
    let args = makeTypeNames();
    let s = view(type);
    let start = s.find("(") + 1;
    if (start == 0) { return args; }
    let depth = 0;
    for (let i = start; i < s.size(); i++) {
        let ch = s.byteAt(i);
        if (ch == 40) { depth++; }
        if ((ch == 44 || ch == 41) && depth == 0) {
            args.push(s.subview(start, i).toString());
            start = i + 1;
        }
        if (ch == 41) { depth--; }
    }
    return args;
}

func baseType(type: String) -> String {
    let s = view(type);
    let end = s.find("(");
    if (end < 0) { return type; }
    return s.subview(0, end).toString();
}

func substitute(type: String, vars: Substitutions) -> String {
    if (vars.contains(type)) { return vars.getOr(type, ""); }
    let args = typeArgs(type);
    if (args.size() == 0) { return type; }
    let result = baseType(type) + "(";
    for (let i = 0; i < args.size(); i++) {
        if (i > 0) { result = result + ","; }
        result = result + substitute(args.getOr(i, ""), vars);
    }
    return result + ")";
}

func unify(pattern: String, actual: String, vars: Substitutions) -> Bool {
    if (actual == "_" || pattern == "_") { return true; }
    if (startsWith(pattern, "$")) {
        if (vars.contains(pattern)) { return vars.getOr(pattern, "") == actual; }
        return vars.put(pattern, actual);
    }
    if (pattern == actual) { return true; }
    if (baseType(pattern) != baseType(actual)) { return false; }
    let lhs = typeArgs(pattern);
    let rhs = typeArgs(actual);
    if (lhs.size() != rhs.size() || lhs.size() == 0) { return false; }
    for (let i = 0; i < lhs.size(); i++) {
        if (!unify(lhs.getOr(i, ""), rhs.getOr(i, ""), vars)) { return false; }
    }
    return true;
}

func satisfies(type: String, constraint: String) -> Bool {
    if (constraint == "Type" || constraint == "Any") { return true; }
    if (constraint == "Integer") { return integerType(type); }
    if (constraint == "Signed") { return integerType(type) && !startsWith(type, "U"); }
    if (constraint == "Unsigned") { return integerType(type) && startsWith(type, "U"); }
    if (constraint == "Numeric") { return width(type) > 0; }
    if (constraint == "Floating") { return realType(type); }
    return false;
}

func typeOfSyntax(c: Context, id: Int) -> String {
    let m = c.model;
    if (id == 0) { return ""; }
    let kind = kindOf(m, id);
    if (kind == "NamedType") {
        let name = canonicalType(scalar(m, id, "name"));
        if (c.substitutions.contains(name)) { return c.substitutions.getOr(name, ""); }
        if (primitive(name) || (name == "_" && c.policy)) { return name; }
        let ds = lookupName(c, name);
        for (let i = 0; i < ds.size(); i++) {
            let d = declAt(ds, i);
            let k = kindOf(m, d.id);
            if (k == "StructDecl" || k == "EnumDecl" || k == "UnionDecl") {
                m.targets.put(id, d.id);
                return qualified(d.space, d.name);
            }
        }
        return report(m, id, "Unknown type: " + name);
    }
    if (kind == "ApplyType") {
        let name = scalar(m, id, "name");
        if (name != "Fn" && name != "CFn") {
            let ds = lookupName(c, name);
            let d = declAt(ds, 0);
            if (kindOf(m, d.id) != "GenericStructDecl") { return report(m, id, "Unknown type: " + name); }
            let n = 0;
            while (child(m, id, "arguments", n) != 0) { n++; }
            if (n == 0 || child(m, d.id, "parameters", n - 1) == 0 || child(m, d.id, "parameters", n) != 0) {
                return report(m, id, "Wrong type argument count: " + name);
            }
            name = qualified(d.space, d.name);
        }
        let result = name + "(";
        for (let i = 0; child(m, id, "arguments", i) != 0; i++) {
            if (i > 0) { result = result + ","; }
            result = result + typeOfSyntax(c, child(m, id, "arguments", i));
        }
        return result + ")";
    }
    if (kind == "ArrayType") {
        let extent = child(m, id, "size");
        let length = "";
        if (extent != 0) {
            if (kindOf(m, extent) != "IntLiteral") { return report(m, id, "Expected constant array extent"); }
            let size = astGet(m.tree, extent, "value");
            length = toString(Int(size.number));
        }
        return "Array(" + typeOfSyntax(c, child(m, id, "element")) + "," + length + ")";
    }
    if (kind == "PointerType") { return "Ptr(" + typeOfSyntax(c, child(m, id, "base")) + ")"; }
    if (kind == "ConstType") { return "Const(" + typeOfSyntax(c, child(m, id, "base")) + ")"; }
    return report(m, id, "Unsupported type: " + kind);
}

func operatorToken(name: String) -> String {
    if (name == "Add") { return "+"; }
    if (name == "Subtract") { return "-"; }
    if (name == "Multiply") { return "*"; }
    if (name == "Divide") { return "/"; }
    if (name == "Equal") { return "=="; }
    if (name == "NotEqual") { return "!="; }
    if (name == "Less") { return "<"; }
    if (name == "LessEqual") { return "<="; }
    if (name == "Greater") { return ">"; }
    if (name == "GreaterEqual") { return ">="; }
    return "";
}

func constraintText(m: SemanticModel, id: Int) -> String {
    let name = scalar(m, id, "name");
    if (kindOf(m, id) != "ApplyType") { return name; }
    let text = name + "(";
    for (let i = 0; child(m, id, "arguments", i) > 0; i++) {
        if (i > 0) { text = text + ","; }
        text = text + constraintText(m, child(m, id, "arguments", i));
    }
    return text + ")";
}

func validateConstraint(m: SemanticModel, id: Int) -> Void {
    let name = scalar(m, id, "name");
    let first = child(m, id, "arguments");
    let second = child(m, id, "arguments", 1);
    if (name == "AllOf" || name == "AnyOf" || name == "Not") {
        if (name == "Not" && (first == 0 || second > 0)) { report(m, id, "Not expects exactly one constraint"); }
        if (first == 0) { report(m, id, name + " expects at least one constraint"); }
        for (let j = 0; child(m, id, "arguments", j) > 0; j++) {
            validateConstraint(m, child(m, id, "arguments", j));
        }
    } else if (name == "Operator") {
        let op = scalar(m, first, "name");
        if (operatorToken(op) == "") { report(m, id, "Unknown operator constraint: " + op); }
    } else if (name == "Member") {
        if (second == 0 || child(m, id, "arguments", 2) > 0) { report(m, id, "Member expects name and type"); }
    } else if (name != "Numeric" && name != "Integer" && name != "Unsigned" && name != "Signed" &&
               name != "Floating" && name != "Any") {
        report(m, id, "Unknown constraint: " + name);
    }
}

// Match the signature without evaluating the operator implementation.
func binaryOperator(c: Context, token: String, a: String, b: String) -> Declaration {
    let ds = lookupName(c, token);
    let m = c.model;
    for (let i = 0; i < ds.size(); i++) {
        let d = declAt(ds, i);
        let ctx = contextFor(m, d, makeSubstitutions(), "", c.depth);
        let x = child(m, d.id, "parameters");
        let y = child(m, d.id, "parameters", 1);
        if (x == 0 || y == 0 || child(m, d.id, "parameters", 2) > 0) { continue; }
        if (typeOfSyntax(ctx, child(m, x, "type")) == a && typeOfSyntax(ctx, child(m, y, "type")) == b) { return d; }
    }
    return declAt(ds, -1);
}

func satisfiesRule(c: Context, type: String, rule: String) -> Bool {
    let name = baseType(rule);
    let args = typeArgs(rule);
    if (name == "AllOf" || name == "AnyOf") {
        for (let i = 0; i < args.size(); i++) {
            let yes = satisfiesRule(c, type, args.getOr(i, ""));
            if (yes && name == "AnyOf") { return true; }
            if (!yes && name == "AllOf") { return false; }
        }
        return name == "AllOf";
    }
    if (name == "Not") { return !satisfiesRule(c, type, args.getOr(0, "")); }
    let m = c.model;
    if (name == "Member") {
        let ds = lookupName(c, type);
        let d = declAt(ds, 0);
        let body = child(m, d.id, "body");
        for (let i = 0; child(m, body, "statements", i) > 0; i++) {
            let field = child(m, body, "statements", i);
            if (kindOf(m, field) == "VarDecl" && declName(m, field) == args.getOr(0, "")) {
                return typeOfSyntax(c, child(m, field, "type")) == canonicalType(args.getOr(1, ""));
            }
        }
        return false;
    }
    if (name == "Operator") {
        let op = operatorToken(args.getOr(0, ""));
        let result = type;
        if (op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=") { result = "Bool"; }
        let expected = canonicalType(args.getOr(1, result));
        if (width(type) > 0) { return result == expected; }
        let d = binaryOperator(c, op, type, type);
        return d.id > 0 && typeOfSyntax(c, child(m, d.id, "result")) == expected;
    }
    return satisfies(type, rule);
}

func hasHole(type: String) -> Bool {
    if (type == "_") { return true; }
    if (view(type).find("_") < 0) { return false; }
    let parts = typeArgs(type);
    for (let i = 0; i < parts.size(); i++) {
        if (hasHole(parts.getOr(i, ""))) { return true; }
    }
    return false;
}
