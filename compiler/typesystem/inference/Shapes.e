import std.strings;

// Canonical spelling is shared by --types, overload resolution and the
// specialization cache. Decompose only the outer constructor at each step.
specialize TypeArgs = std.Map(String, String);
specialize TypeParts = std.SharedVector(String);

func arrayElement(name: String) -> String {
    if (!startsWith(name, "[")) { return ""; }
    let bytes = view(name);
    let end = len(bytes) - 1;
    while (end > 0 && bytes.byteAt(end) != 59) { end--; }
    if (end < 2) { return ""; }
    return name[1:end];
}

func pointerBase(name: String) -> String {
    if (startsWith(name, "*const ")) { return name[7:len(name)]; }
    if (startsWith(name, "*")) { return name[1:len(name)]; }
    return "";
}

func familyName(name: String) -> String {
    let pos = view(name).find("(");
    if (pos <= 0 || !endsWith(name, ")")) { return ""; }
    return name[0:pos];
}

func cScalar(name: String) -> Bool {
    return name == "Int" || name == "Int64" || name == "String";
}

// C callbacks may carry opaque pointers. Void is allowed only as the result.
func cAbi(name: String) -> Bool {
    return cScalar(name) || pointerBase(name) != "";
}

func cSignature(name: String) -> Bool {
    if (!startsWith(name, "CFn(")) { return false; }
    let parts = typeParts(name);
    for (let i = 0; i < parts.size(); i++) {
        let part = parts.getOr(i, "");
        if (i + 1 == parts.size()) {
            if (part != "Void" && !cAbi(part)) { return false; }
        } else if (!cAbi(part)) { return false; }
    }
    return parts.size() > 0 && appliedName(parts, "CFn") == name;
}

func fnParts(name: String) -> TypeParts {
    if (!startsWith(name, "Fn(") && !startsWith(name, "CFn(")) { return makeTypeParts(); }
    return typeParts(name);
}

func typeParts(name: String) -> TypeParts {
    let parts = makeTypeParts();
    let family = familyName(name);
    if (family == "") { return parts; }
    let depth = 0;
    let start = len(family) + 1;
    let bytes = view(name);
    for (let i = start; i < len(bytes); i++) {
        let ch = bytes.byteAt(i);
        if (depth == 0 && (ch == 44 || ch == 41)) {
            parts.push(name[start:i]);
            start = i + 1;
        } else if (ch == 40 || ch == 91) { depth++; }
        else if (ch == 41 || ch == 93) { depth--; }
    }
    return parts;
}

func appliedName(parts: TypeParts, family: String) -> String {
    let out = std.Vector(UInt8)();
    out.append(family + "(");
    for (let i = 0; i < parts.size(); i++) {
        if (i > 0) { out.append(","); }
        out.append(parts.getOr(i, ""));
    }
    out.append(")");
    return out.toString();
}

func applyTypes(args: TypeArgs, name: String) -> String {
    if (args.contains(name)) { return args.getOr(name, ""); }
    let base = pointerBase(name);
    if (base != "") { return name[0:len(name) - len(base)] + applyTypes(args, base); }
    let element = arrayElement(name);
    if (element != "") { return "[" + applyTypes(args, element) + name[len(element) + 1:len(name)]; }
    let parts = typeParts(name);
    if (parts.size() == 0) { return name; }
    for (let i = 0; i < parts.size(); i++) {
        parts.set(i, applyTypes(args, parts.getOr(i, "")));
    }
    return appliedName(parts, familyName(name));
}

func mentions(name: String, key: String, records: Bool = true) -> Bool {
    if (name == key) { return true; }
    let base = pointerBase(name);
    if (base != "") { return mentions(base, key, records); }
    let element = arrayElement(name);
    if (element != "") { return mentions(element, key, records); }
    // Stage 0 treats record specializations as opaque in generic signatures.
    if (!records && familyName(name) != "Fn") { return false; }
    let parts = typeParts(name);
    for (let i = 0; i < parts.size(); i++) {
        if (mentions(parts.getOr(i, ""), key, records)) { return true; }
    }
    return false;
}

// Composite types are invariant. Scalar widening is ranked separately,
// after all arguments have contributed their constraints.
func matchShape(args: TypeArgs, pattern: String, actual: String) -> Bool {
    if (actual == "") { return false; }
    if (pattern == "_" || actual == "_") { return true; }
    if (args.contains(pattern)) {
        let old = args.getOr(pattern, "");
        if (old != "") { return old == actual; }
        args.put(pattern, actual);
        return true;
    }
    if (pattern == actual) { return true; }
    let base = pointerBase(pattern);
    if (base != "") {
        if (startsWith(pattern, "*const ") != startsWith(actual, "*const ")) { return false; }
        return matchShape(args, base, pointerBase(actual));
    }
    let element = arrayElement(pattern);
    if (element != "") {
        let other = arrayElement(actual);
        if (other == "" || pattern[len(element) + 1:len(pattern)] != actual[len(other) + 1:len(actual)]) { return false; }
        return matchShape(args, element, other);
    }
    if (familyName(pattern) != familyName(actual)) { return false; }
    let left = typeParts(pattern);
    let right = typeParts(actual);
    if (left.size() == 0 || left.size() != right.size()) { return false; }
    for (let i = 0; i < left.size(); i++) {
        if (!matchShape(args, left.getOr(i, ""), right.getOr(i, ""))) { return false; }
    }
    return true;
}

func sameTypes(a: TypeArgs, b: TypeArgs) -> Bool {
    if (a.size() != b.size()) { return false; }
    for (let i = 0; i < a.size(); i++) {
        let key = a.keyOr(i, "");
        if (a.getOr(key, "") != b.getOr(key, "")) { return false; }
    }
    return true;
}

// Empty axes denote runtime extents. A comma separates axes of the
// same rectangular array, while nested arrays retain their own brackets.
func arrayShape(name: String) -> String {
    let element = arrayElement(name);
    if (element == "") { return ""; }
    return name[len(element) + 2:len(name) - 1];
}

func heapArray(name: String) -> Bool {
    return arrayElement(name) != "" && (arrayShape(name) == "" || startsWith(arrayShape(name), ","));
}

func axes(shape: String) -> TypeParts {
    let result = makeTypeParts();
    let start = 0;
    for (let i = 0; i <= len(shape); i++) {
        if (i == len(shape) || view(shape).byteAt(i) == 44) {
            result.push(shape[start:i]);
            start = i + 1;
        }
    }
    return result;
}

func fixedLength(shape: String) -> Int {
    let dims = axes(shape);
    let total = Int64(1);
    for (let i = 0; i < dims.size(); i++) {
        let n = parseInt(dims.getOr(i, ""));
        if (!n.ok) { return -1; }
        total *= Int64(n.value);
        if (total > Int64(2147483647)) { return -1; }
    }
    return Int(total);
}
