func bad() -> Syntax { return quote { missing + 1 }; }
func outer() -> Syntax { return bad(); }
func pass(x: Syntax) -> Syntax { return x; }
