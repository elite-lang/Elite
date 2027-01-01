# Propagate result and sibling constraints through nested calls.
compare("${use}
    func zero(T: Type(Integer)) -> T { return 0; }
    func take(T: Type, a: T, b: T) -> T { return a; }
    func test(n: Int16) -> Int16 { let x = take(zero(), n); return x; }" ok)
compare("${use}
    func zero(T: Type(Integer)) -> T { return 0; }
    func choose(a: Bool) -> Bool { return a; }
    func choose(a: Int16) -> Int16 { return a; }
    func test() -> Int16 { return choose(zero()); }" ok)
compare("${use}
    func zero(T: Type(Integer)) -> T { return 0; }
    func choose(a: Int) -> Int { return a; }
    func choose(a: Int16) -> Int16 { return a; }
    func test() -> Int { return choose(zero()); }" "Ambiguous overload")
compare("${use}
    func zero(T: Type(Integer)) -> T { return 0; }
    func id(T: Type, x: T) -> T { return x; }
    func test() -> Int { let n = id(zero()); return 42; }" "No matching overload")
compare("${use}
    func zero(T: Type(Integer)) -> T { return 0; }
    func id(T: Type, x: T) -> T { return x; }
    func test() -> Bool { return id(zero()); }" "No matching overload")
compare("${use}
    func id(T: Type, x: T) -> T { return x; }
    func pair(T: Type(Integer), n: Int) -> [T; 2] { return [1,2]; }
    func test() -> [Int16; 2] { return id(pair(1)); }" ok)
compare("${use}
    func seed(A: Type, R: Type(Integer), value: A) -> R { return 0; }
    func id(T: Type, x: T) -> T { return x; }
    func test() -> Int16 { return id(id(seed(value: true))); }" ok)
compare("${use}
    func seed(A: Type, R: Type(Integer), value: A) -> R { return 0; }
    func id(T: Type, x: T) -> T { return x; }
    func map(T: Type, U: Type, x: T, f: Fn(T, U)) -> U { return f(x); }
    func test() -> Int16 { return id(map(42, (x: _) => seed(x))); }" ok)
compare("${use}
    func seed(A: Type, R: Type(Integer), value: A) -> R { return 0; }
    func id(T: Type, x: T) -> T { return x; }
    func choose(T: Type, a: T, b: T) -> T { return a; }
    func test(n: Int16) -> Int16 { let x = choose(b: id(seed(1)), a: n); return x; }" ok)
compare("${use}
    func seed(A: Type, R: Type(Integer), value: A) -> R { return 0; }
    func id(T: Type, x: T) -> T { return x; }
    func choose(x: Bool) -> Bool { return x; }
    func choose(x: Int16) -> Int16 { return x; }
    func test() -> Int16 { return choose(id(seed(true))); }" ok)
compare("${use}
    func seed(A: Type, R: Type(Integer), value: A) -> R { return 0; }
    func id(T: Type, x: T) -> T { return x; }
    func test() -> Bool { return id(id(seed(true))); }" "No matching overload")

# Callbacks can constrain earlier siblings, but cycles need independent evidence.
compare("${use}
    func zero(T: Type(Integer)) -> T { return 0; }
    func map(T: Type, U: Type, x: T, f: Fn(T, U)) -> U { return f(x); }
    func id(T: Type, x: T) -> T { return x; }
    func test() -> Int64 { return map(42, (x: _) => id(zero())); }" ok)
compare("${use}
    func call(T: Type, U: Type, f: Fn(T, U, Int), g: Fn(T, U)) -> Int { return f(21, g(21)); }
    func test() -> Int { return call((a: Int, b: _) => a + b, (x: _) => x); }" ok)
compare("${use}
    func relay(A: Type, B: Type, C: Type, f: Fn(A, B), g: Fn(B, C)) -> C {
    return g(f(42)); }
    func test() -> Int { return relay((a: _) => a, (b: _) => b); }" ok)
compare("${use}
    func relay(A: Type, B: Type, C: Type, f: Fn(A, B), g: Fn(B, C)) -> C {
    return g(f(42)); }
    func test() -> Int { return relay(g: (b: _) => b, f: (a: _) => a); }" ok)
compare("${use}
    func relay(A: Type, B: Type, C: Type, f: Fn(A, B), g: Fn(B, C)) -> C {
    return g(f(42)); }
    func test() -> Int { let v = relay((a: _) => a, (b: _) => b); return v; }" "No matching overload")
compare("${use}
    func cycle(A: Type, B: Type, f: Fn(A, B), g: Fn(B, A)) -> Int { return 42; }
    func test() -> Int { return cycle((a: _) => a, (b: _) => b); }" "No matching overload")
compare("${use}
    func apply(T: Type, U: Type, x: T, f: Fn(T, U)) -> U { return f(x); }
    func test(x: Int16) -> Int64 { return apply(x, (a: _) => a); }" ok)

compare("${use} func pair(a:Int,b:Int)->Int{return a;}
    func f()->Int{return pair(a:1,a:2);}" "Duplicate argument: a")
compare("${use} func id(T:Type,x:T)->T{return x;}
    func f()->Int{return id(bad());}" "Unknown function: bad")

# Later uses constrain earlier declarations without bypassing definite assignment.
compare("${use}
    func f() -> Int { let g = (x: _) => x; return g(0); }" ok)
compare("${use}
    func f() -> Int {
    let g: Fn(_, Int) = (n: _) => n + 1; return g(42); }" ok)
compare("${use}
    func f() -> Int {
    let g = (x: _) => x; let h = g; let n: Int = 42; return h(n); }" ok)
compare("${use}
    func f(v: Int64) -> Int64 {
    let g = (x: _) => x; return g(1) + g(v); }" ok)
compare("${use}
    func f(b: Bool, v: Int64) -> Int64 {
    let g = (x: _) => x; if (b) { return g(1); } else { return g(v); } }" ok)
compare("${use}
    func zero(T: Type(Integer)) -> T { return 0; }
    func f(b: Bool) -> Int {
    let x = zero(); if (b) { return x; } return 42; }" ok)
compare("${use}
    func id(T: Type, x: T) -> T { return x; }
    func zero(T: Type(Integer)) -> T { return 0; }
    func f() -> Int { let n = id(zero()); return n; }" ok)
compare("${use}
    func id(T: Type, x: T) -> T { return x; }
    func seed(A: Type, R: Type(Integer), value: A) -> R { return 0; }
    func f() -> Int { let x = id(seed(1)); return x; }" ok)
compare("${use}
    func zero(T: Type(Integer)) -> T { return 0; }
    func f() -> Int {
    let x = zero(); if (true) { let x: Int = 1; return x; } return 0; }" "No matching overload")
compare("${use}
    func f() -> Int {
    let x: _; let y = x; x = 42; return y; }" "possibly uninitialized")
compare("${use}
    func f() -> Int {
    let g = (x: _) => x; let v = g(true); return g(1); }" "Cannot infer lambda parameter" "Argument type mismatch")
compare("func f() -> Int { let g = (x: _) => x; return g(42); }" "Specify Fn type" "Cannot infer lambda parameter")
compare("${use}
    func f(b: Bool) -> Int {
    let x: _; match b { true => { x = 42; }, false => { x = 1; } } return x; }" ok)
compare_type("${use} func zero(T: Type(Integer))->T{return 0;}
    func f()->Int{let x=zero();let a=x;let b:Int16=a;return b;}" x Int16 Int16)
compare_type("${use} func zero(T: Type(Integer))->T{return 0;}
    func f()->Int{let x=zero();return x;}" x Int Int32)
compare("${use} func zero(T: Type(Integer))->T{return 0;}
    func get(T: Type(Integer), v:T)->T{let x=zero();return x;}
    func f(a:Int64,b:Int16)->Int16{let first=get(a);return get(b);}" ok "first: Int64\n")

# A returning arm cannot leave a variable uninitialized at the join.
compare("${use} func f(b:Bool)->Int{let x:Int; match b {
    true => {return 1;}, _ => {x=2;} } return x;}" ok)
compare("${use} func f(b:Bool)->Int{let x:Int; match b {
    true => {x=1;}, false => {} } return x;}" "possibly uninitialized")
compare("${use} func f(b:Bool)->Int{let x:Int; match b {
    true => {x=1;}, true => {x=2;} } return x;}" "Duplicate match pattern")
compare("${use} func f(b:Bool)->Int{let x:Int; match b {
    true => {x=1;} } return x;}" "Non-exhaustive match")
compare("${use} func pick(x:Int)->Int{return 1;} func pick(x:Int64)->Int{return 2;}
    func f()->Int{let g=pick;return g(1);}" "Ambiguous function reference")
