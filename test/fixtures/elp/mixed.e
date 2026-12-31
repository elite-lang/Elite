@private func twice(x: Int) -> Int { return x * 2; }
macro twiceMacro(x) { return twice(x); }
@comptime func compileValue(x: Int) -> Int { return twice(x); }
func plus(x: Int, y: Int = 1) -> Int { return x + y; }
