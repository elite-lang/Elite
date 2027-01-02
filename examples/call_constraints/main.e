import safety;

func clear(p: *Int) -> Int { *p = 0; return 0; }
func set(p: *Int, value: Int) -> Int { *p = value; return value; }
func inspect(p: *Int) -> Int { return *p; }
func visit(p: *Int) -> Int { return inspect(p); }

@comptime func exclude(all: Function, ignored: Function) -> Function {
    return all - ignored;
}

let Write = clear | set;
let Read = exclude(Write | inspect, Write);
let protect = safety.forbidDuring(visit, Write);

func main() -> Int {
    let n = 42;
    if (containsFunction(Read, inspect) && isEmptyFunction(Write & Read)
        && isSubsetFunction(Read, ~Write)) { return visit(&n); }
    return 1;
}
