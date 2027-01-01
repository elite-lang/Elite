import compiler.grammar.Grammar;
import compiler.grammar.Reader;
import compiler.parser.Sglr;
import std.strings;

specialize Projections = std.Map(String, Int);

// Two layouts around an empty option can divide the same whitespace in
// several ways. Intern projected derivations bottom up, retaining rule IDs
// even for anonymous user productions. Zero is unseen, -1 is on the DFS path.
func grammarConflict(g: Grammar, parsed: ParseResult) -> Int {
    let raw = ambiguityOffset(parsed);
    if (raw < 0) { return raw; }
    let ids = makeIndices();
    for (let i = 0; i < parsed.graph.links.size(); i++) { ids.push(0); }
    let keys = makeProjections();
    let pending = makeIndices();
    pending.push(parsed.root);
    while (pending.size() > 0) {
        let top = pending.size() - 1;
        let id = at(pending, top);
        let edge = linkAt(parsed.graph, id);
        let name = g.names.getOr(edge.symbol - 256, "");
        if (endsWith(name, ".#layout")) {
            ids.set(id, 1);
            pending.removeAt(top);
            continue;
        }
        ids.set(id, -1);
        let key = "";
        let index = edge.choices;
        while (index >= 0) {
            let a = choiceAt(parsed.graph, index);
            let left = 0;
            let right = 0;
            if (a.left >= 0) {
                left = at(ids, a.left);
                if (left < 0) { return raw; }
                if (left == 0) { pending.push(a.left); break; }
            }
            if (a.right >= 0) {
                right = at(ids, a.right);
                if (right < 0) { return raw; }
                if (right == 0) { pending.push(a.right); break; }
            }
            let current = toString(a.rule) + ":" + toString(left) + ":" + toString(right);
            if (g.lexical.contains(name) || edge.symbol < 256) {
                current = current + ":" + toString(edge.begin) + ":" + toString(edge.end);
            }
            if (key != "" && key != current) { return edge.begin; }
            key = current;
            index = a.next;
        }
        if (index >= 0) { continue; }
        if (!keys.contains(key)) { keys.put(key, keys.size() + 2); }
        ids.set(id, keys.getOr(key, 0));
        pending.removeAt(top);
    }
    return -1;
}
