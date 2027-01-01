// Prefer widening within a family, then signed widening, then exact floating conversion.
@comptime func implicitCost(src: Type, dst: Type) -> Int {
    let bits = bitWidth(src);
    let width = bitWidth(dst);
    if (isFloat(src)) {
        if (isFloat(dst) && width >= bits) { return width - bits; }
        return -1;
    }
    if (isInteger(dst)) {
        if (isSigned(src) == isSigned(dst) && width >= bits) { return width - bits; }
        if (!isSigned(src) && isSigned(dst) && width > bits) { return 100 + width - bits; }
        return -1;
    }
    if (isFloat(dst)) {
        if (width == 32 && bits <= 24) { return 200 + width; }
        if (width == 64 && bits <= 53) { return 200 + width; }
    }
    return -1;
}

// Rank a common numeric type after all distinct inputs can widen to it.
// A negative rank excludes this target without changing direct conversions.
@comptime func promotionRank(total: Int64, target: Type) -> Int64 {
    return total;
}

// Lower is better. Equal ranks are ambiguous, negative ranks reject a call.
func overloadRank(cost: Int, converted: Int, defaults: Int) -> Int {
    if (converted == 0) { return defaults * 3; }
    return (cost + converted + defaults) * 3;
}

@comptime func acceptType(rule: String, T: Type) -> Bool {
    if (rule == "Numeric") { return isInteger(T) || isFloat(T); }
    if (rule == "Integer") { return isInteger(T); }
    if (rule == "Signed") { return isInteger(T) && isSigned(T); }
    if (rule == "Unsigned") { return isInteger(T) && !isSigned(T); }
    if (rule == "Floating") { return isFloat(T); }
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
    if (rule == "NotEqual") { return "!="; }
    if (rule == "Greater") { return ">"; }
    if (rule == "GreaterEqual") { return ">="; }
    if (rule == "LessEqual") { return "<="; }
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

// Without an explicit result, require Bool for comparisons and T otherwise.
func operatorReturnsBool(token: String) -> Bool {
    return token == "==" || token == "!=" || token == "<" ||
           token == "<=" || token == ">" || token == ">=";
}
