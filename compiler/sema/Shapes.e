import std.strings;

// Canonical spelling is shared by --types, overload resolution and the
// specialization cache. Decompose only the outer constructor at each step.
specialize TypeArgs = std.Map(String, String);
specialize TypeParts = std.Vector(String);

func arrayElement(name: String) -> String {
    if (!startsWith(name, "[")) { return ""; }
    let end = len(name) - 1;
    while (end > 0 && view(name).byteAt(end) != 59) { end--; }
    if (end < 2) { return ""; }
    return name[1:end];
}

func pointerBase(name: String) -> String {
    if (startsWith(name, "*const ")) { return name[7:len(name)]; }
    if (startsWith(name, "*")) { return name[1:len(name)]; }
    return "";
}

func applicationName(name: String) -> String {
    if (!endsWith(name, ")")) { return ""; }
    let end = view(name).find("(");
    if (end <= 0) { return ""; }
    return name[0:end];
}

func fnParts(name: String) -> TypeParts {
    if (!startsWith(name, "Fn(")) { return makeTypeParts(); }
    return applicationParts(name);
}

func applicationParts(name: String) -> TypeParts {
    let parts = makeTypeParts();
    let family = applicationName(name);
    if (family == "") { return parts; }
    let depth = 0;
    let start = len(family) + 1;
    for (let i = start; i < len(name); i++) {
        let ch = view(name).byteAt(i);
        if (depth == 0 && (ch == 44 || ch == 41)) {
            parts.push(name[start:i]);
            start = i + 1;
        } else if (ch == 40) { depth++; }
        else if (ch == 41) { depth--; }
    }
    return parts;
}

func fnName(parts: TypeParts) -> String { return application("Fn", parts); }

func application(family: String, parts: TypeParts) -> String {
    let out = stringBuilder();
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
    let parts = applicationParts(name);
    if (parts.size() == 0) { return name; }
    for (let i = 0; i < parts.size(); i++) {
        parts.set(i, applyTypes(args, parts.getOr(i, "")));
    }
    return application(applicationName(name), parts);
}

func mentions(name: String, key: String) -> Bool {
    if (name == key) { return true; }
    let base = pointerBase(name);
    if (base != "") { return mentions(base, key); }
    let element = arrayElement(name);
    if (element != "") { return mentions(element, key); }
    let parts = applicationParts(name);
    for (let i = 0; i < parts.size(); i++) {
        if (mentions(parts.getOr(i, ""), key)) { return true; }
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
    if (applicationName(pattern) != applicationName(actual)) { return false; }
    let left = applicationParts(pattern);
    let right = applicationParts(actual);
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
