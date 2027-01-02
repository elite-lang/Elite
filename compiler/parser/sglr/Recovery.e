import compiler.parser.grammar.Lower;
import compiler.parser.grammar.Reader;
import compiler.parser.sglr.Table;
import compiler.parser.sglr.Forest;
import compiler.parser.sglr.Sglr;
import std.bitset;
import std.strings;

@private func tokenRule(name: String, origin: SdfOrigin, rhs: SdfSymbols, expected: String) -> SdfRule {
    return SdfRule(name, "", origin, rhs, false, "", "", false, expected);
}

// Keep strict rules immutable. Recovery rules consume budget even when
// empty, so they are excluded from the nullable fixed point.
func recoveryLR(strict: LR) -> LR {
    let g = strict.grammar;
    let rules = g.rules.clone();
    let marked = makeIds();
    for (let i = 0; i < g.repairs.size(); i++) {
        marked.push(rules.size());
        rules.push(sdfRuleAt(g.repairs, i));
    }
    for (let i = 0; i < g.rules.size(); i++) {
        let r = sdfRuleAt(g.rules, i);
        if (r.lexical) { continue; }
        let rhs = r.rhs.clone();
        for (let j = 0; j < rhs.size(); j++) {
            let s = rhs.getOr(j, reference(""));
            if (s.insertable == 0) { continue; }
            let name = "#token." + toString(i) + "." + toString(j);
            rhs.set(j, reference(name));
            let literal = makeSdfSymbols();
            literal.push(s);
            rules.push(tokenRule(name, r.loc, literal, ""));
            let expected = std.Vector(UInt8)();
            expected.appendByte(s.insertable);
            marked.push(rules.size());
            rules.push(tokenRule(name, r.loc, makeSdfSymbols(), expected.toString()));
        }
        rules.set(i, SdfRule(r.sort, r.ctor, r.loc, rhs, r.lexical, r.group, r.assoc, r.bracket, r.expected));
    }
    let any = bitSet(256);
    for (let i = 0; i < 256; i++) { any.add(i); }
    for (let i = 0; i < strict.bySort.size(); i++) {
        let sort = strict.bySort.keyOr(i, "");
        if (!startsWith(sort, "#layout.")) { continue; }
        let ids = strict.bySort.getOr(sort, makeIds());
        let r = sdfRuleAt(g.rules, ids.getOr(0, -1));
        let name = "#water." + sort;
        let water = makeSdfSymbols();
        water.push(SdfSymbol("", any, 0));
        marked.push(rules.size());
        rules.push(tokenRule(name, r.loc, water, ""));
        let layout = makeSdfSymbols();
        layout.push(reference(sort));
        layout.push(reference(name));
        rules.push(tokenRule(sort, r.loc, layout, ""));
    }
    let mask = bitSet(rules.size());
    for (let i = 0; i < marked.size(); i++) { mask.add(marked.getOr(i, -1)); }
    return buildLR(SdfTable(rules, g.repairs, g.constructors, g.rejected, g.forbidden, g.tighter), mask);
}

func parseBytes(t: LR, text: String, budget: Int) -> ParseResult {
    return parseScoped(t, text, budget, makeSyntaxScopes());
}

func parseScoped(t: LR, text: String, budget: Int, scopes: SyntaxScopes) -> ParseResult {
    let strict = runSglr(t, text, 0, scopes);
    if (strict.roots.size() > 0 || budget <= 0) { return strict; }
    let repaired = runSglr(recoveryLR(t), text, budget, scopes);
    if (repaired.roots.size() == 0) { return strict; }
    return ParseResult(repaired.table, strict.offset, repaired.roots, repaired.forest);
}

// Report the first least-cost derivation in source order. A shared empty
// repair can occur more than once along that path.
func repairReport(result: ParseResult, repairsOnly: Bool = false) -> String {
    let pending = makeIds();
    pending.push(result.roots.getOr(0, -1));
    let out = std.Vector(UInt8)();
    if (!repairsOnly) { out.append("recovered " + toString(result.offset)); }
    while (pending.size() > 0) {
        let top = pending.size() - 1;
        let n = nodeAt(result.forest, pending.getOr(top, -1));
        pending.removeAt(top);
        if (result.table.recovery.contains(n.rule)) {
            let rule = sdfRuleAt(result.table.grammar.rules, n.rule);
            if (out.size() > 0) { out.append("\n"); }
            out.append(toString(n.begin) + "-" + toString(n.end) + " " + rule.expected);
        }
        if (n.alternatives.size() == 0) { continue; }
        let path = n.alternatives.handle.items.state.slots[0];
        for (let i = path.size() - 1; i >= 0; i--) { pending.push(path.getOr(i, -1)); }
    }
    return out.toString();
}
