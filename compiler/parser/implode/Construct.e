import compiler.ast.Tree;
import compiler.ast.Schema;
import compiler.parser.implode.Bindings;
import compiler.parser.grammar.Lower;
import std.strings;

// Delay materializing tokens until the schema selects text, integer or child.
struct Part { let id: Int; let text: String; let token: String; let span: AstSpan; }
specialize Parts = std.SharedVector(Part);
specialize AstSlots = std.SharedVector(Parts);
struct BuildSite { let tree: AstTree; let span: AstSpan; let rule: SdfRule; }

func partAt(parts: Parts, index: Int) -> Part {
    return parts.getOr(index, Part(0, "", "", AstSpan(0, 0, 0)));
}

func slotAt(slots: AstSlots, index: Int) -> Parts {
    if (index < 0 || index >= slots.size()) { return makeParts(); }
    return slots.handle.items.state.slots[index];
}

func nodeSlot(id: Int, span: AstSpan) -> Parts {
    let slot = makeParts();
    slot.push(Part(id, "", "", span));
    return slot;
}

// Reuse the left-recursive list's vector to keep list construction linear.
func flattenSlots(slots: AstSlots, first: Int) -> Parts {
    let parts = slotAt(slots, first);
    for (let i = first + 1; i < slots.size(); i++) {
        let more = slotAt(slots, i);
        for (let j = 0; j < more.size(); j++) { parts.push(partAt(more, j)); }
    }
    return parts;
}

func buildNode(site: BuildSite, kind: String, fields: AstValues, generated: Bool) -> AstResult {
    let result = astMake(site.tree, kind, site.span, fields);
    if (result.id > 0) {
        let loc = site.rule.loc;
        site.tree.origins.put(result.id, AstOrigin(loc.moduleName, loc.start, loc.end,
            site.rule.sort + "." + site.rule.ctor, generated));
    }
    return result;
}

func namedNode(site: BuildSite, kind: String, name: String) -> AstResult {
    let fields = makeAstValues();
    fields.push(astText("name", name));
    return buildNode(site, kind, fields, true);
}

@private func unquote(text: String, out: std.Vector(UInt8)) -> String {
    let s = view(text);
    if (s.size() < 2 || s.byteAt(0) != 34 || s.byteAt(s.size() - 1) != 34) { return "Expected quoted string"; }
    for (let i = 1; i < s.size() - 1; i++) {
        let c = s.byteAt(i);
        if (c == 92) {
            i++;
            if (i >= s.size() - 1) { return "Incomplete escape"; }
            c = s.byteAt(i);
            if (c == 110) { c = 10; }
            else if (c == 116) { c = 9; }
            else if (c == 114) { c = 13; }
            else if (c != 34 && c != 92) { return "Unknown string escape"; }
        }
        out.appendByte(c);
    }
    return "";
}

// Classify the magnitude before arithmetic. Wide literals retain the exact
// spelling, including leading zeroes, through the unsigned 64-bit maximum.
@private func decimal(text: String, field: String, fields: AstValues, wide: Bool) -> String {
    let s = view(text);
    let negative = s.byteAt(0) == 45;
    let i = 0;
    if (negative) { i++; }
    let error = "invalid decimal integer: " + text;
    if (i == s.size()) { return error; }
    while (i + 1 < s.size() && s.byteAt(i) == 48) { i++; }
    for (let j = i; j < s.size(); j++) {
        if (s.byteAt(j) < 48 || s.byteAt(j) > 57) { return error; }
    }
    let digits = s[i:s.size()].toString();
    let limit = "9223372036854775807";
    if (negative) { limit = "9223372036854775808"; }
    if (len(digits) > 19 || (len(digits) == 19 && limit < digits)) {
        if (!wide || negative || len(digits) > 20 || (len(digits) == 20 && "18446744073709551615" < digits)) {
            return error;
        }
        fields.push(astText("spelling", text));
        return "";
    }
    let number = Int64(0);
    while (i < s.size()) {
        number = number * Int64(10) - Int64(s.byteAt(i) - 48);
        i++;
    }
    if (!negative) { number = Int64(0) - number; }
    fields.push(astInteger(field, number));
    return "";
}

func appendPart(site: BuildSite, fields: AstValues, spec: AstRule, part: Part, kind: String) -> String {
    if (part.id > 0) { fields.push(astChild(spec.field, part.id)); return ""; }
    if (spec.target == "Integer") { return decimal(part.text, spec.field, fields, kind == "IntLiteral"); }
    if (spec.target == "Text") {
        let value = part.text;
        let modifier = site.rule.sort == "Elite.Modifier" &&
            (site.rule.ctor == "Intrinsic" || site.rule.ctor == "Assembly");
        if (modifier || (kind == "StringLiteral" && site.rule.sort == "Elite.ScalarArg" && site.rule.ctor == "StringLiteral")) {
            let out = std.Vector(UInt8)();
            let error = unquote(value, out);
            if (error != "") { return error; }
            value = out.toString();
            if (modifier) {
                if (site.rule.ctor == "Intrinsic") { value = "$intrinsic:" + value; }
                else { value = "$asm:" + value; }
            }
        }
        fields.push(astText(spec.field, value));
        return "";
    }
    if (part.token == "") { return "expected a token or child for " + spec.field; }
    let token = "Sdf.Token." + part.token;
    site.tree.extensions.put(token, "Syntax|text:Text!|");
    let values = makeAstValues();
    values.push(astText("text", part.text));
    let child = buildNode(BuildSite(site.tree, part.span, site.rule), token, values, false);
    if (child.id == 0) { return child.error; }
    fields.push(astChild(spec.field, child.id));
    return "";
}

func construct(site: BuildSite, binding: Binding, slots: AstSlots) -> AstResult {
    let kind = binding.kind;
    let rule = view(nodeSchema(site.tree, kind));
    if (rule.size() == 0) { return AstResult(0, "unknown kind: " + kind); }
    let pos = rule.find("|") + 1;
    let fields = makeAstValues();
    let index = 0;
    let order = view(binding.order);
    while (pos < rule.size()) {
        let spec = astRule(rule, pos);
        pos = spec.next;
        if (spec.field == binding.omit) { continue; }
        if (spec.field == binding.field) {
            let error = appendPart(site, fields, spec, Part(0, binding.value, "", site.span), kind);
            if (error != "") { return AstResult(0, error); }
            continue;
        }
        let slot = index;
        if (order.size() > 0) { slot = order.byteAt(index) - 48; }
        if (slot < 0 || slot >= slots.size()) {
            return AstResult(0, "missing grammar slot for Elite." + kind + "." + spec.field);
        }
        index++;
        let parts = slotAt(slots, slot);
        for (let j = 0; j < parts.size(); j++) {
            let error = appendPart(site, fields, spec, partAt(parts, j), kind);
            if (error != "") { return AstResult(0, error); }
        }
    }
    if (index != slots.size()) { return AstResult(0, "extra grammar slots for Elite." + kind); }
    if (kind == "IntLiteral") {
        let first = fields.getOr(0, astText("", ""));
        if (first.field == "spelling") { kind = "WideIntLiteral"; }
    }
    return buildNode(site, kind, fields, false);
}
