// Numeric families: 0 signed, 1 unsigned, 2 floating point.
// A negative cost forbids conversion. Prefer the smallest lossless widening
// within a family, then signed widening, then exact floating conversion.
func implicitCost(src: Int, bits: Int, dst: Int, width: Int) -> Int {
    if (src == dst && width >= bits) { return width - bits; }
    if (src == 1 && dst == 0 && width > bits) { return 100 + width - bits; }
    if (src != 2 && dst == 2) {
        let precision = 24;
        if (width == 64) { precision = 53; }
        if (bits <= precision) { return 200 + width; }
    }
    return -1;
}

// Lower is better. Equal ranks are ambiguous, negative ranks reject a call.
func overloadRank(cost: Int, converted: Int, defaults: Int) -> Int {
    if (converted == 0) { return defaults * 3; }
    return (cost + converted + defaults) * 3;
}

// Family 3 covers non-numeric types. Projects may add constraints by name.
func acceptType(rule: String, family: Int, bits: Int, name: String) -> Bool {
    if (rule == "Numeric") { return family < 3; }
    if (rule == "Integer") { return family < 2; }
    if (rule == "Signed") { return family == 0; }
    if (rule == "Unsigned") { return family == 1; }
    if (rule == "Floating") { return family == 2; }
    return false;
}

// Reserve the two ranks after each concrete score for constrained (1)
// and unconstrained (2) generic candidates with the same conversion cost.
func genericRank(base: Int, kind: Int) -> Int { return base + kind; }

// Operator requirement names are package policy. The compiler verifies the
// actual binary signature before the generic body can be selected.
func operatorToken(rule: String) -> String {
    if (rule == "Add") { return "+"; }
    if (rule == "Subtract") { return "-"; }
    if (rule == "Multiply") { return "*"; }
    if (rule == "Divide") { return "/"; }
    if (rule == "Equal") { return "=="; }
    if (rule == "Less") { return "<"; }
    return "";
}

// The first argument is the candidate. String arguments receive names from
// the constraint syntax, while Type arguments are resolved in the caller.
@comptime func Member(T: Type, name: String, expected: Type) -> Bool {
    return hasField(T, name, expected);
}

@comptime func Method(T: Type, name: String, signature: Type) -> Bool {
    return hasMethod(T, name, signature);
}

@comptime func AllOf(T: Type, rules: Constraint[]) -> Bool {
    for (rule in rules) {
        if (!rule(T)) { return false; }
    }
    return true;
}

@comptime func AnyOf(T: Type, rules: Constraint[]) -> Bool {
    for (rule in rules) {
        if (rule(T)) { return true; }
    }
    return false;
}

@comptime func Not(T: Type, rule: Constraint) -> Bool {
    return !rule(T);
}
