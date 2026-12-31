func main() -> Int {
    let result = 0;
    {
        import syntax MathSyntax;
        import helpers;
        result = twice!(2 ** 3) + helpers.twice(3);
    }
    return result;
}
