import transform;

func add(a: Int, b: Int) -> Int { return a + b; }

func main() -> Int {
    let x = 20;
    // The grammar calls takeTwo on the unevaluated argument.
    return trimCalls!(add(add(x, 1, missing()), 21, missing()));
}
