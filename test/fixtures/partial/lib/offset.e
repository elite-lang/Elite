func offset(x: Int, stride: Int) -> Int { return x * $(literal(stride)); }
@comptime func twice(x: Int) -> Int { return x * 2; }
func add(x: Int, @comptime bias: Int) -> Int { return x + bias; }
