func rewriteValue(n: Syntax) -> Syntax { return quote { missing }; }
func main() -> Int {
    let tree = quote { 1 + 2 };
    let changed = tree.rewrite("Elite.IntLiteral", rewriteValue);
    return $(changed);
}
