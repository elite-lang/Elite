import operations;
import scale;

@comptime func offset() -> Int { return 2; }

func calculate(n: Int) -> Int { return operations.combine(Int, scale.twice(n), offset()); }
