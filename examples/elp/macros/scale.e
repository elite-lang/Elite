import base;

@comptime func makeBias(seed: Int) -> Int { return base.doubleSeed(seed) + 1; }

func twice(x: Int) -> Int { return base.combine(Int, x, x); }
