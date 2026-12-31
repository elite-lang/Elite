func main() -> Int {
    let a = 6;
    {
        import syntax Vector;
        import vector;
        let expr: Syntax = quote { Vec(a, 1) <*> Vec(6, 6) };
        let a = 0;
        return $(expr);
    }
}
