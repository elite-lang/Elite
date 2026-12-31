// The parser tracks which productions can reach each nonterminal.
specialize Names = std.Set(String);
specialize Edges = std.Map(String, Names);

func copyNames(names: Names) -> Names { return names.clone(); }

func main() -> Int {
    let graph = makeEdges();
    let names = makeNames();
    names.add("Identifier");
    graph.put("Expr", names);

    let branch = graph.cloneWith(copyNames);
    let targets = branch.getOr("Expr", makeNames());
    targets.add("Call");
    let original = graph.getOr("Expr", makeNames());
    if (original.contains("Call") || !targets.contains("Identifier")) { return 1; }
    return 42;
}
