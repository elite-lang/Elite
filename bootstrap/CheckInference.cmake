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

# Type-only record families carry ordered type arguments through projections.
set(pair "${use} struct Pair(A:Type, B:Type){let left:A; let right:B;}")
compare("${pair} func f()->Int16{let p:Pair(Int16,_)=Pair(42,true);return p.left;}" ok "p: Pair\\(Int16,Bool\\)")
compare("${pair} func f()->Bool{let p:Pair(_,_)=Pair(right:true,left:1);return p.right;}" ok)
compare("${pair} func f()->Int16{let p:Pair(_,Pair(Int16,_))=Pair(true,Pair(42,1));return p.right.left;}" ok)
compare("${pair} func f()->Int{let p:Pair(Fn(Int,_),_)=Pair((x:_)=>x+1,true);let g=p.left;return g(41);}" ok)
compare("${pair} func f()->Int{let p:const Pair(Int,_)=Pair(42,true);return p.left;}" ok)
compare("${pair} func f()->Int{let p=Pair(Int,Bool)(42,true);return p.left;}" ok)
compare("${pair} func f(p:Pair(Int,Bool))->Int{let x:Pair(_,Bool);x=p;return x.left;}" ok)
compare("${pair} func f(p:Pair(Int,Bool))->Int{let x:Pair(_,Int);x=p;return x.left;}" "Partial type mismatch")
compare("${pair} func f(x:Pair(Int,Bool))->Bool{let p:Pair(Bool,_)=x;return p.right;}" "Partial type mismatch")
compare("${pair} struct Other(T:Type){let n:T;}
    func f(x:Other(Int))->Int{let p:Pair(_,_)=x;return 0;}" "Partial type mismatch")
compare("${pair} func f()->Int{let p:Pair(Int,_);return 0;}" "Cannot infer type: p")
compare("${pair} func f()->Int16{let p:Pair(Int16,_)=Pair(80000,true);return p.left;}" "Integer literal out of range")
compare("${pair} func f()->Int{let p=Pair(xx:42,right:true);return p.left;}" "Unknown field: xx")
compare("${pair} func f(p:Pair(Int))->Int{return 1;}" "Wrong type argument count" "Unknown type")
compare("${pair} func left(A:Type,B:Type,p:Pair(A,B))->A{return p.left;}" "Cannot infer unused type parameter: B")

# Exact binary signatures and default comparison results.
compare("${use}
    func add(T: Type(Integer, Operator(Add)), x: T) -> T { return x+x; }
    func f() -> Int { return add(21); }" ok)
compare("${use}
    func less(T: Type(Operator(Less)), a: T, b: T) -> Bool { return a < b; }
    func test() -> Bool { return less(1, 2); }" ok)
compare("${use}
    func ge(T: Type(Operator(GreaterEqual)), a: T, b: T) -> Bool { return a >= b; }
    func test() -> Bool { return ge(2, 1); }" ok)
compare("${use} struct Box { let value: Int; }
    func sum(T: Type(Operator(Add)), x: T) -> T { return x; }
    func f() -> Box { return sum(Box(0)); }" "No matching overload")
compare("${use} struct Box { let value: Int; }
    operator +(x: Box, y: Box) -> Int { return x.value+y.value; }
    func sum(T: Type(Operator(Add, Int)), x: T) -> Int { return x+x; }
    func f() -> Int { return sum(Box(21)); }" ok)
compare("${use} struct Box { let value: Int; }
    operator +(x: Box, y: Box) -> Int { return x.value+y.value; }
    func sum(T: Type(Operator(Add)), x: T) -> T { return x; }
    func f() -> Box { return sum(Box(0)); }" "No matching overload")
compare("${use}
    func f(T: Type(Operator(Unknown)), x: T) -> T { return x; }" "Unknown operator constraint")
compare("${use} struct Box { let value: Int; }
    func choose(T: Type(Operator(Add)), x: T) -> Int { return missing(); }
    func choose(T: Type, x: T) -> Int { return 42; }
    func test() -> Int { return choose(Box(1)); }" ok)
compare("${use} struct Box { let value: Int; }
    func get(T: Type(Member(value, Int)), x: T) -> Int { return x.value; }
    func f() -> Int { return get(Box(42)); }" ok)
compare("${use} struct X { let n: Int; }
    func get(T: Type(Member(value, Int)), x: T) -> Int { return x.value; }
    func f() -> Int { return get(X(42)); }" "No matching overload")
compare("${use} struct X { let value: Bool; }
    func get(T: Type(Member(value, Int)), x: T) -> Int { return x.value; }
    func f() -> Int { return get(X(true)); }" "No matching overload")

# Resolve imported reflection wrappers at the generic declaration.
file(MAKE_DIRECTORY "${work}/widths")
file(WRITE "${work}/widths/rules.e" [=[
@comptime func Field(T: Type, key: String, expected: Type) -> Bool {
    return hasField(T, key, expected);
}
@comptime func Is(T: Type, expected: Type) -> Bool {return sameType(T, expected);}
@comptime func HasValue(T: Type) -> Bool {return hasField(T, "value", Int);}
@private @comptime func Local(T: Type) -> Bool {return true;}
]=])
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func f(T: Type(Member(x)), v: T) -> T { return v; }
    func test() -> Data { return f(Data(1, true)); }" ok)
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func f(T: Type(widths.Is(Data)), v: T) -> T { return v; }
    func test() -> Data { return f(Data(1, true)); }" ok)
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func pick(T: Type(widths.Field(x, Int), widths.Field(y, Bool)), v: T) -> Int { return v.x; }
    func f() -> Int { return pick(Data(42, true)); }" ok)
compare("${use} import widths; func f(T: Type(widths.Field(x)), v: T) -> T { return v; }" "Wrong constraint argument count")
compare("${use} import widths; func f(T: Type(widths.Is(Int), widths.Is(Int)), v: T) -> T { return v; }" "Duplicate generic constraint")
compare("${use} import widths; func f(T: Type(widths.Field(Fn(Int), Int)), v: T) -> T { return v; }" "Expected name for")
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func f(T: Type(widths.Field(x, Int), widths.Field(y, Int)), v: T) -> T { return v; }
    func test() -> Data { return f(Data(1, true)); }" "No matching overload")
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func f(T: Type(widths.Field(x, Int), widths.Field(x, Bool)), v: T) -> T { return v; }
    func test() -> Data { return f(Data(1, true)); }" "No matching overload")
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func pick(T: Type(AnyOf(AllOf(Integer, Not(Unsigned)), widths.Field(x, Int))), v: T) -> T { return v; }
    func f() -> Int { return pick(1); }" ok)
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func pick(T: Type(AnyOf(AllOf(Integer, Not(Unsigned)), widths.Field(x, Int))), v: T) -> T { return v; }
    func f() -> Data { return pick(Data(42, true)); }" ok)
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func pick(T: Type(AnyOf(AllOf(Integer, Not(Unsigned)), widths.Field(x, Int))), v: T) -> T { return v; }
    func f(v: UInt32) -> UInt32 { return pick(v); }" "No matching overload")
compare("${use} import widths; func get(T: Type(widths.HasValue), x: T) -> Int { return x.value; } struct Data { let value: Int; }
    func test() -> Int { return get(Data(42)); }" ok)
compare("${use} import widths; func get(T: Type(widths.HasValue), x: T) -> Int { return x.value; } struct Data { let value: Bool; }
    func test() -> Int { return get(Data(true)); }" "No matching overload")
compare("${use} import widths; func get(T: Type(widths.HasValue), x: T) -> Int { return x.value; }
    func get(T: Type, x: T) -> Int { return 42; }
    func test() -> Int { return get(true); }" ok)
compare("${use} import widths;
    func f(T: Type(widths.Local), x: T) -> T { return x; }" "Unknown type predicate")
compare("${use}
    func f(T: Type(widths.Word), x: T) -> T { return x; }" "Unknown package")

# A constraint uses the predicate imported by its owner even when the caller
# imports a different package exporting the same name.
file(APPEND "${work}/widths/rules.e" [=[
@comptime func Word(family:Int, bits:Int, name:String)->Bool{return family<2 && bits==32;}
func NamedBox(f:Int,b:Int,n:String)->Bool{return f==3 && n=="Box";}
func Wrong(f:Int,b:Int,n:String)->Int{return b;}
]=])
file(MAKE_DIRECTORY "${work}/other" "${work}/ops")
file(WRITE "${work}/other/rules.e" "func Word(f:Int,b:Int,n:String)->Bool{return f==0 && b==16;}")
file(WRITE "${work}/ops/take.e" "${use} import widths;
    func take(T:Type(widths.Word,Signed),x:T)->T{return x;}")
compare("${use} import ops; import other; func f(x:Int)->Int{return take(x);}" ok)
compare("${use} import ops; import other; func f(x:Int16)->Int16{return take(x);}" "No matching overload")
compare("${use} import ops; import other; func f(x:UInt32)->UInt32{return take(x);}" "No matching overload")
compare("${use} import other; import widths;
    func pick(T:Type(other.Word),x:T)->Bool{return true;}
    func pick(T:Type(widths.Word),x:T)->Int{return 42;}
    func f(x:Int16,y:Int)->Int{if(pick(x)){return pick(y);}return 0;}" ok)
compare("${use} import widths; struct Box{let value:Int;}
    func get(T:Type(widths.NamedBox,Member(value,Int)),x:T)->Int{return x.value;}
    func f()->Int{return get(Box(42));}" ok)
compare("${use} import widths; func f(T:Type(widths.Wrong),x:T)->T{return x;}" "Expected widths.Wrong")
