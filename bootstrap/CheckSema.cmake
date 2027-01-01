cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(grammar "${root}/src/Parser/Elite.sdf3")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap semantic checks")
file(MAKE_DIRECTORY "${work}/app" "${work}/lib" "${work}/inference")
configure_file("${root}/library/inference/rules.e" "${work}/inference/rules.e" COPYONLY)
file(WRITE "${work}/lib/math.e" "func inc(x: Int) -> Int {return x+1;} @private func hidden() -> Int {return 1;}")
file(WRITE "${work}/lib/other.e" "func twice(x: Int) -> Int {return x*2;}")
set(path "${work}/app/main.e")

# Check success and failure independently, so two crashes or two rejections
# cannot count as a match. Match the Stage 0 error category where applicable.
function(compare source expected)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${ELITE}" --check "${path}" WORKING_DIRECTORY "/"
        RESULT_VARIABLE refStatus ERROR_VARIABLE refError OUTPUT_QUIET)
    execute_process(COMMAND "${DRIVER}" --types "${grammar}" "${path}" WORKING_DIRECTORY "/"
        RESULT_VARIABLE status ERROR_VARIABLE error OUTPUT_VARIABLE types)
    if(expected STREQUAL "ok")
        if(NOT status STREQUAL "0" OR NOT refStatus STREQUAL "0" OR NOT error STREQUAL ""
           OR (ARGC GREATER 2 AND NOT types MATCHES "${ARGV2}"))
            message(FATAL_ERROR "${source}: Stage 0 ${refStatus} ${refError} driver ${status} ${error} [${types}] expected ${ARGV2}")
        endif()
    else()
        set(reason "${expected}")
        set(location "main[.]e")
        if(ARGC GREATER 3)
            set(location "${ARGV3}")
        endif()
        if(ARGC GREATER 2)
            set(reason "${ARGV2}")
        endif()
        if(NOT refStatus STREQUAL "1" OR NOT status STREQUAL "1" OR NOT types STREQUAL ""
           OR NOT refError MATCHES "${expected}" OR NOT error MATCHES "${reason}" OR NOT error MATCHES "${location}:[0-9]+:[0-9]+:")
            message(FATAL_ERROR "${source}: Stage 0 ${refStatus} ${refError} driver ${status} ${error} expected ${expected} / ${reason}")
        endif()
    endif()
endfunction()

compare("func f() -> Int { let x = 42; return x; }" ok "x: Int\n")
compare("func f() -> Int { return unknown; }" "Unbound variable: unknown")
compare("func f() -> Int { let x = 1; let x = 2; return x; }" "Duplicate variable: x")
compare("func f() -> Int { let x = 1; x = true; return x; }" "Invalid assignment")
compare("func f() -> Int { let x: Bool = 1; return 0; }" "Initializer mismatch")
compare("func f() -> Int { return true; }" "Return type mismatch")
compare("func f() -> Int { let x = 1; }" "missing return")
compare("func f() -> Int { if (1) { return 1; } return 2; }" "Expected Bool")
compare("func f(b: Bool) -> Int { let x = if (b) {1} else {2}; return x; }" ok "x: Int\n")
compare("func f() -> Int {return g(1);} func g(x: Int) -> Int {return x;}" ok)
compare("func f() -> Int {return f();}" ok)
compare("func f(x: Int, y: Int = 1) -> Int {return x+y;} func g() -> Int {return f(2);}" ok)
compare("func g(x: Int) -> Int {return x;} func g(x: Bool) -> Bool {return x;}
    func f() -> Bool {let answer = g(true); return answer;}" ok "answer: Bool")
compare("struct Pair { let x: Int; let y: Int; } func f() -> Int { let p = Pair(1,2); return p.x; }" ok "p: Pair")
compare("import lib; func f() -> Int {return twice(inc(1));}" ok)
compare("import lib; func f() -> Int {return hidden();}" "Unknown function: hidden")
compare("func f() -> Int {return inc(1);}" "Unknown function: inc")
compare("func f(x: Int) -> Int64 { return x; }" "Return type mismatch")
compare("func f(x: Int) -> Int64 { import inference; return x; }" ok)
compare("func f(x: Int) -> Int64 { { import inference; let y: Int64 = x; } return x; }" "Return type mismatch")

set(use "import inference;")
compare("${use} func f(x: Int64) -> Int { return x; }" "No implicit conversion")
compare("${use} func f(x: Int16) -> UInt32 { return x; }" "No implicit conversion")
compare("${use} func f(a: Int16, b: UInt16) -> Int {let sum=a+b; return sum;}" ok "sum: Int\n")
compare("${use} func f(x: Int64) -> Int { return cast(Int, x); }" ok)
compare("${use} func f() -> Int {let x: _; x = 42; return x;}" ok "x: Int\n")
compare("${use} func f(b: Bool, v: Int64) -> Int64 {
    let x: _; if (b) { x = 42; } else { x = v; } return x; }" ok "x: Int64")
compare("${use} func f(b: Bool) -> Int {let x: _; if(b){x=1;} return x;}" "uninitialized")
compare("${use} func f(b: Bool) -> Int {let x: _; while(b){x=1; break;} return x;}" "uninitialized")
compare("${use} func f(b: Bool) -> Int {let x: _; if(b){x=true;} else {x=1;} return x;}" "Cannot infer type")
compare("${use} func f(b: Bool) -> Int {let x: _; if(b){let x=true; x=false;} x=42; return x;}" ok)
compare("${use} func f(v: Int64) -> Int64 {
    let x: _; x=1; for (let i=0; i<3; i++) {x=v;} return x;}" ok "x: Int64")
compare("${use} func f() -> Int {let a: _; let b: _; b=42; a=b; return a;}" ok "a: Int\n")
compare("${use} func f() -> Int {let a: _; let b: _; a=b; b=42; return a;}" "uninitialized")
compare("${use} func id(T: Type, x: T) -> T {return x;}
    func f() -> Bool {let value = id(true); let n = id(2); return value;}" ok "value: Bool")
set(generic "func doubleIt(T: Type(Integer), x: T) -> T {return x+x;}")
compare("${use} ${generic} func f() -> Int {return doubleIt(2);}" ok)
compare("${use} ${generic} func f() -> Float {return doubleIt(1.5);}" "No matching overload")
compare("func f(n: Int) -> Int { n = 2; return n; }" "Invalid assignment")
compare("func f(x: Int) -> Int {return x;} func f(n: Int) -> Int {return n;}" "Duplicate overload")
compare("struct Pair {let x: Int; let x: Bool;}" "Duplicate field")
compare("struct Bad {let x: Missing;}" "Unknown type")
compare("${use} const x: Int16 = 1; const y: Int64 = x; func f() -> Int64 {return y;}" ok "y: Int64")
compare("${use} func take(n: Int16) -> Int {return 42;} func f() -> Int {return take(-32768);}" ok)
compare("${use} func take(n: Int16) -> Int {return 42;} func f() -> Int {return take(32768);}" "Integer literal out of range")
set(zero "func zero(T: Type(Integer)) -> T {return 0;}")
compare("${use} ${zero} func f() -> Int64 {return zero();}" ok)
compare("${use} ${zero} func f() -> Bool {return zero();}" "No matching overload")
compare("${use} func f(b: Bool) -> Int {let x: _; if (b) {return 1;} else {x=2;} return x;}" ok)
compare("${use} func f(b: Bool) -> Int {let a: _; let b2: _; a=b2; b2=a; return a;}" "Cannot infer type")
compare("func f() -> Int {\n  return undef;\n}" "2:10: Unbound variable" "2:10: Unbound variable")

# Compare inferred local types directly against the references emitted
# by Stage 0, including a branch join and a generic instantiation.
function(compare_type source name bootstrapType irType)
    compare("${source}" ok "${name}: ${bootstrapType}\n")
    execute_process(COMMAND "${ELITE}" --emit-ir "${path}" WORKING_DIRECTORY "/"
        OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
    if(NOT ir MATCHES "LocalRefExpr : ${irType} @${name}#[0-9]+ ")
        message(FATAL_ERROR "No Stage 0 local ${name} of type ${irType} in ${ir}")
    endif()
endfunction()
compare_type("${use} func f(flag: Bool, wide: Int64) -> Int64 {
    let joined: _; if(flag){joined=1;} else {joined=wide;} return joined;}" joined Int64 Int64)
compare_type("${use} func f(a: Int16, b: UInt16) -> Int {
    let promoted = a+b; return promoted;}" promoted Int Int32)
compare_type("${use} func id(T: Type, x: T) -> T {return x;}
    func f() -> Bool {let selected = id(true); return selected;}" selected Bool Bool)

compare("func f() -> Int {let xs = [1,2,3]; let first = xs[0]; return first;}" ok "first: Int\n")
compare("func f() -> Int {let xs: [Int; 2] = [1,2]; return len(xs);}" ok)
compare("func f() -> Int {let xs = [1,true]; return xs[0];}" "Array element type mismatch")

# Check real bootstrap code using the new semantic pass, not only fixtures.
set(self "${root}/compiler/sema/Types.e")
execute_process(COMMAND "${ELITE}" --check "${self}" WORKING_DIRECTORY "/"
    OUTPUT_QUIET COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${DRIVER}" --check "${grammar}" "${self}" WORKING_DIRECTORY "/"
    OUTPUT_VARIABLE result COMMAND_ERROR_IS_FATAL ANY)
if(NOT result STREQUAL "checked\n")
    message(FATAL_ERROR "Self-check returned [${result}]")
endif()
compare("${use} func take(x: Int16)->Int{return 1;} func take(x: UInt16)->Int{return 2;}
    func g()->Int{return take(1);}" "Ambiguous overload")
compare("func f(a: Int)->Int {return f(true);}" "Argument type mismatch")
compare("func f()->Int {return 1;} func g()->Int{let f=1;return f();}" "Not callable")
compare("func g(b:Bool)->Bool {let x: Bool; let z = b && (x=true); return x;}" "uninitialized")
compare("func g(b:Bool)->Bool {let x: Bool; let z = b || (x=false); return x;}" "uninitialized")

# Structural inference preserves array length and pointer access.
compare("${use} func f() -> Int { let a: [_; 2] = [1,2]; return a[0]; }" ok)
compare("${use} func f(p: *Int) -> Int { let q: *_ = p; return *q; }" ok)
compare("${use} func f() -> Int { let a: [_; 3] = [1,2]; return a[0]; }" "Partial type mismatch")
compare("${use} func f(p: *const Int) -> Int { let q: *_ = p; return *q; }" "Partial type mismatch")
compare("${use} func read(T: Type, p: *T) -> T { return *p; }
    func test(p: *const Int) -> Int { return read(p); }" "No matching overload")
compare("${use} func head(T: Type, a: [T; 2]) -> T { return a[0]; }
    func test(a: [Int; 3]) -> Int { return head(a); }" "No matching overload")

# Function values and contextual lambda inference.
compare("${use} func f() -> Int64 {
    let g: Fn(_, Int64) = (n: Int) => n; return g(42); }" ok)
compare("${use} func f() -> Int {
    let g: Fn(Int, Fn(Int, _)) = (x: _) => (y: _) => x + y;
    let h = g(40); return h(2); }" ok)
compare("${use} func f() -> Bool {
    let g: Fn(Int, _) = (n: _) => n == 42; return g(42); }" ok)
compare("${use} func f() -> Int {
    let g: Fn(_, Int) = (n: _) => n + 1; return 0; }" "Cannot infer lambda parameter")
compare("${use}
    func chain(T: Type, U: Type, V: Type, g: Fn(U, V), f: Fn(T, U), x: T) -> V { return g(f(x)); }
    func test() -> Bool { return chain((y: _) => !y, (x: _) => x == 0, 1); }" ok)
compare("${use}
    func apply(T: Type, U: Type, f: Fn(T, U), x: T) -> U { return f(x); }
    func apply(f: Fn(Bool, Bool), x: Bool) -> Bool { return f(x); }
    func test() -> Int { let a = apply((x: _) => x + 1, 41); return a; }" ok)
compare("${use} func id(T: Type, x: T) -> T { return x; } func f() -> Int { let g: Fn(Int, Int) = id; return g(1); }" ok)
compare("${use} func id(T: Type, x: T) -> T { return x; }
    func f() -> Int { let g: Fn(_, Int) = id; return g(42); }" ok)
compare("${use} func id(T: Type, x: T) -> T { return x; }
    func f() -> Bool { let g: Fn(Bool, _) = id; return g(true); }" ok)
compare("${use} func pick(n: Int) -> Bool { return true; } func pick(n: Bool) -> Int { return 42; }
    func f() -> Int { let g: Fn(_, Int) = pick; return g(true); }" ok)
compare("${use} func id(T: Type, x: T) -> T { return x; }
    func f() -> Int { let g: Fn(_, _) = id; return g(42); }" "No overload matches Fn type")
compare("${use} func pick(n: Int) -> Bool { return true; } func pick(n: Bool) -> Int { return 42; }
    func f() -> Int { let g: Fn(_, _) = pick; return 42; }" "Ambiguous function reference")

# Validate constraints even on uncalled declarations.
compare("${use} func g(T: Type(Not(Integer, Signed)), v: T) -> T { return v; }" "Not expects exactly one constraint")
compare("${use} func g(T: Type(Integer, AllOf(Signed, Integer)), v: T) -> T { return v; }" "Duplicate generic constraint")
compare("${use} func g(T: Type(AnyOf()), v: T) -> T { return v; }" "AnyOf expects at least one constraint")
compare("${use}
    func g(T: Type(Integer, Signed), v: T) -> T { return v; }
    func g(T: Type(AllOf(Integer, Signed)), v: T) -> T { return v; }" "Duplicate generic signature")
compare("${use} func pick(T: Type(AnyOf(AllOf(Integer, Signed), Floating)), x:T)->T{return x;}
    func f()->Int{let result=pick(42);return result;}" ok "result: Int\n")
compare("${use} func pick(T: Type(AllOf(Integer, Not(Unsigned))), x:T)->T{return x;}
    func f(x:UInt32)->UInt32{return pick(x);}" "No matching overload")

# Changing only U must trigger another check of the generic body.
compare("${use} func mix(T: Type, U: Type, a: T, b: U)->T{return a+b;}
    func test()->Int{let n=mix(1,2);return mix(n,true);}"
    "Expected equal numeric types" "Invalid operands")
compare_type("${use} func second(T: Type, U: Type, a: T, b: U)->U{return b;}
    func f()->Bool{let selected=second(1,true);return selected;}" selected Bool Bool)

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

# Declaration binding is eager, but evaluation must skip unreachable rules.
file(APPEND "${work}/widths/rules.e" [=[
@comptime func FirstInt(T: Type) -> Bool {
    if (typeArgumentCount(T) == 0) { return false; }
    return sameType(typeArgument(T, 0), Int);
}
@comptime func BadIndex(T: Type) -> Bool { return sameType(typeArgument(T, 2), Int); }
]=])
file(MAKE_DIRECTORY "${work}/logic")
file(WRITE "${work}/logic/rules.e" [=[
@comptime func keep(rule: Constraint) -> Constraint { return rule; }
@comptime func Either(T: Type, a: Constraint, b: Constraint) -> Bool {
    let first: Constraint = keep(a);
    if (first(T)) { return true; }
    return b(T);
}
@comptime func None(T: Type, rules: Constraint[]) -> Bool {
    let saved: Constraint[] = rules;
    for (item in saved) {
        if (item(T)) { return false; }
    }
    return true;
}
@comptime func FieldWhere(T: Type, key: String, rule: Constraint) -> Bool {
    if (!hasField(T, key)) { return false; }
    return rule(fields(T)[0].type);
}
]=])
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(Not(AllOf(Integer, widths.BadIndex))), v: T) -> Int { return 42; }
    func f() -> Int { return g(Data(1, true)); }" ok)
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(AnyOf(Member(x), widths.BadIndex)), v: T) -> Int { return 42; }
    func f() -> Int { return g(Data(1, true)); }" ok)
compare("${use} import widths; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(Not(widths.BadIndex)), v: T) -> Int { return 42; }
    func f() -> Int { return g(Data(1, true)); }" "Type argument index out of bounds"
    "Type argument index out of bounds" "widths/rules[.]e")
compare("${use} import widths; struct Pair(A: Type, B: Type) { let x: A; let y: B; }
    func first(T: Type(widths.FirstInt), p: T) -> Int { return p.x; }
    func test() -> Int { return first(Pair(Int, Bool)(42, true)); }" ok)
compare("${use} import widths; struct Pair(A: Type, B: Type) { let x: A; let y: B; }
    func first(T: Type(widths.FirstInt), p: T) -> Int { return p.x; }
    func test() -> Int { return first(Pair(Bool, Int)(true, 42)); }" "No matching overload")
compare("${use} import widths; struct Pair(A: Type, B: Type) { let x: A; let y: B; }
    func first(T: Type(widths.FirstInt), p: T) -> Int { return p.x; }
    func bad(T: Type(widths.BadIndex), p: T) -> Int { return 0; }
    func test() -> Int { return bad(Pair(Int, Bool)(42, true)); }" "Type argument index out of bounds"
    "Type argument index out of bounds" "widths/rules[.]e")
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.Either(widths.Field(x, Int), widths.BadIndex)), v: T) -> T { return v; }
    func f() -> Data { return g(Data(1, true)); }" ok)
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.None(Integer, Floating, Member(x))), v: T) -> T { return v; }
    func f() -> Bool { return g(true); }" ok)
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.FieldWhere(x, AllOf(widths.Word, Signed))), v: T) -> T { return v; }
    func f() -> Data { return g(Data(1, true)); }" ok)
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.None(Integer, Member(x), widths.BadIndex)), v: T) -> T { return v; }
    func f() -> Data { return g(Data(1, true)); }" "No matching overload")
compare("${use} import widths; import logic; struct Data { let x: Int; let y: Bool; }
    func g(T: Type(logic.Either(Integer, Signed), logic.Either(Floating, Unsigned)), v: T) -> T { return v; }
    func f() -> Int { return g(1); }" "No matching overload")
compare("${use}
    func id(T: Type, x: T) -> T { return x; }
    func test() -> Int { return eval(id(42)); }" ok)
compare("${use}
    func id(T: Type, x: T) -> T { if (T == Int) { return x + 1; } return x; }
    func main() -> Int { return id(20) + id(Int, 20); }" ok)
compare("func only(T: Type(Integer), x: T) -> T { return x; }
    func f() -> Bool { return only(Bool, true); }" "Unsatisfied constraint")
compare("${use} func id(T:Type,x:T)->T{return x;}
    func f(x:Int)->Int{return eval(id(x));}" "cannot access runtime storage")
compare("${use} func f()->Int{return eval(1/0);}" "division by zero")
compare("${use} func f()->Int{return eval(42+1);}" ok)
compare("${use} func id(T:Type,x:T)->T{return x;}
    func f()->Int{return id(Int,true);}" "Generic argument type mismatch")
compare("${use} func id(T:Type,x:T)->T{if(T==Int){return x+1;}return x;}
    func f()->Bool{return id(Bool,true);}" ok)
