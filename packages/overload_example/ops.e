import inference;

func score(n: Int64) -> Int { return 20; }
func score(n: Int32) -> Int { return 10; }

func combine(x: Int32, y: Int32 = 2) -> Int { return x * 10 + y; }
func combine(x: Float64, y: Float64) -> Int { return 0; }
