import compiler.parser.Sglr;
import std.strings;

specialize RepairRules = std.Map(Int, String);

// Compute least cost on the packed forest. An unproductive cycle starts
// above budget and can only acquire a witness through a finite derivation.
// Keep the first witness on ties, counting each occurrence of a shared edge.
func repairReport(parsed: ParseResult, repairs: RepairRules, budget: Int) -> String {
    if (!parsed.accepted) { return ""; }
    let g = parsed.graph;
    // Lexicographic score (repairs, skipped bytes), preferring insertions.
    let weight = budget + 1;
    let limit = budget * weight + budget;
    let costs = makeIndices();
    let chosen = makeIndices();
    for (let i = 0; i < g.links.size(); i++) {
        costs.push(limit + 1);
        chosen.push(-1);
    }
    let changed = true;
    while (changed) {
        changed = false;
        for (let i = 0; i < g.links.size(); i++) {
            if (at(costs, i) == 0) { continue; }
            let edge = linkAt(g, i);
            let index = edge.choices;
            while (index >= 0) {
                let a = choiceAt(g, index);
                let cost = 0;
                if (repairs.contains(a.rule)) {
                    cost += weight;
                    if (edge.end > edge.begin) { cost++; }
                }
                if (a.left >= 0) { cost += at(costs, a.left); }
                if (a.right >= 0) { cost += at(costs, a.right); }
                if (cost < at(costs, i)) {
                    costs.set(i, cost);
                    chosen.set(i, index);
                    changed = true;
                }
                index = a.next;
            }
        }
    }
    if (at(costs, parsed.root) > limit) { return ""; }
    let pending = makeIndices();
    pending.push(parsed.root);
    let out = stringBuilder();
    while (pending.size() > 0) {
        let last = pending.size() - 1;
        let id = at(pending, last);
        pending.removeAt(last);
        if (at(costs, id) == 0) { continue; }
        let edge = linkAt(g, id);
        let a = choiceAt(g, at(chosen, id));
        if (repairs.contains(a.rule)) {
            out.append(toString(edge.begin) + "-" + toString(edge.end) + " " + repairs.getOr(a.rule, "") + "\n");
        }
        if (a.right >= 0) { pending.push(a.right); }
        if (a.left >= 0) { pending.push(a.left); }
    }
    return out.toString();
}
