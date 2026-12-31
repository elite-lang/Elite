namespace tools {
    @private namespace detail {
        struct State { let n: Int; }
        func read(s: State) -> Int { return s.n; }
    }
    @internal func twice(n: Int) -> Int { return detail.read(detail.State(n)) * 2; }
    @private macro addOne(x) { return x + 1; }
    macro next(x) { return @addOne(x); }

    namespace values {
        const initial: Int = 19;
        struct Box { let n: Int; }
        enum Flag { Off, On }
    }
}
