func score(x: Int) -> Int { return x + 1; }
func main() -> Int {
    import syntax Vector;
    import vector;
    let a = Vec(2, 3);
    let b = Vec(4, 5);
    return score(a) + score(2) + a <*> b + %%7;
}
