// Runtime counterpart of library/inference/rules.e. Stage 1 has syntax
// names here, not the Stage 0 compile-time Type handles.
func canonicalType(name: String) -> String {
    if (name == "Byte") { return "UInt8"; }
    if (name == "string") { return "String"; }
    if (name == "Int32") { return "Int"; }
    if (name == "Float64") { return "Float"; }
    return name;
}

func numericWidth(t: String) -> Int {
    if (t == "Int" || t == "UInt32" || t == "Float32") { return 32; }
    if (t == "Int64" || t == "UInt64" || t == "Float") { return 64; }
    if (t == "Int16" || t == "UInt16") { return 16; }
    if (t == "Int8" || t == "UInt8") { return 8; }
    return 0;
}

func scalarType(t: String) -> Bool {
    return numericWidth(t) > 0 || t == "String" || t == "Bool" || t == "Void";
}

func floating(t: String) -> Bool { return t == "Float" || t == "Float32"; }

func unsignedInteger(t: String) -> Bool {
    return t == "UInt8" || t == "UInt16" || t == "UInt32" || t == "UInt64";
}

func conversion(src: String, dst: String, inference: Bool) -> Int {
    if (src == dst) { return 0; }
    let bits = numericWidth(src);
    let width = numericWidth(dst);
    if (!inference || bits == 0 || width == 0) { return -1; }
    if (floating(src)) {
        if (floating(dst) && width >= bits) { return width - bits; }
        return -1;
    }
    if (floating(dst)) {
        if ((width == 32 && bits <= 24) || (width == 64 && bits <= 53)) { return 200 + width; }
        return -1;
    }
    let unsignedSrc = unsignedInteger(src);
    let unsignedDst = unsignedInteger(dst);
    if (unsignedSrc == unsignedDst && width >= bits) { return width - bits; }
    if (unsignedSrc && !unsignedDst && width > bits) { return 100 + width - bits; }
    return -1;
}

func commonType(a: String, b: String, inference: Bool) -> String {
    if (a == b || b == "") { return a; }
    if (a == "") { return b; }
    if (!inference) { return ""; }
    let candidates = ["Int8", "UInt8", "Int16", "UInt16", "Int", "UInt32", "Int64", "UInt64", "Float32", "Float"];
    let best = "";
    let score = 10000;
    for (let i = 0; i < len(candidates); i++) {
        let t = candidates[i];
        let x = conversion(a, t, true);
        let y = conversion(b, t, true);
        if (x >= 0 && y >= 0 && x + y < score) { best = t; score = x + y; }
    }
    return best;
}

func fitsLiteral(value: Int64, target: String) -> Bool {
    let bits = numericWidth(target);
    if (bits == 0 || floating(target)) { return false; }
    if (bits == 64) { return true; }
    if (!unsignedInteger(target)) { bits--; }
    let limit = Int64(1);
    while (bits > 0) { limit *= Int64(2); bits--; }
    return value >= Int64(0) && value < limit;
}

func binaryType(op: String, a: String, b: String, inference: Bool) -> String {
    if (op == "&&" || op == "||") {
        if (a == "Bool" && b == "Bool") { return "Bool"; }
        return "";
    }
    if (a == "String" && b == a && op == "+") { return a; }
    if ((op == "==" || op == "!=") && a == b && (a == "String" || a == "Bool" || a == "Type")) { return "Bool"; }
    let t = commonType(a, b, inference);
    if (numericWidth(t) == 0) { return ""; }
    if (op == "==" || op == "!=" || op == "<" || op == ">" || op == "<=" || op == ">=") { return "Bool"; }
    if (op == "+" || op == "-" || op == "*" || op == "/") { return t; }
    if (!floating(t) && (op == "%" || op == "<<" || op == ">>" || op == "&" || op == "|" || op == "^")) { return t; }
    return "";
}

func satisfies(rule: String, ty: String) -> Bool {
    if (rule == "Any") { return true; }
    if (rule == "Never") { return false; }
    if (rule == "") { return true; }
    if (numericWidth(ty) == 0) { return false; }
    if (rule == "Numeric") { return true; }
    if (rule == "Floating") { return floating(ty); }
    if (floating(ty)) { return false; }
    if (rule == "Integer") { return true; }
    if (rule == "Unsigned") { return unsignedInteger(ty); }
    if (rule == "Signed") { return !unsignedInteger(ty); }
    return false;
}

func builtinDomain(name: String) -> Bool {
    return name == "Any" || name == "Never" || name == "Integer" || name == "Numeric" ||
           name == "Unsigned" || name == "Signed" || name == "Floating";
}
