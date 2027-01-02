cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(grammar "${root}/src/Parser/Elite.sdf3")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap semantic checks${INFERENCE_ONLY}${STANDARD_ONLY}${ARCHIVE_ONLY}${RECORD_ONLY}${RULE_ONLY}")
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

if(RULE_ONLY)
    set(use "import inference;")
    include("${CMAKE_CURRENT_LIST_DIR}/CheckRuleEval.cmake")
    return()
endif()

if(INFERENCE_ONLY)
    set(use "import inference;")
    include("${CMAKE_CURRENT_LIST_DIR}/CheckInference.cmake")
    return()
endif()

if(RECORD_ONLY)
    compare("struct Box(T:Type){let value:T;} struct B(T:Type){let value:Box(Box(Box(Int)));} struct Root{let member:Box(B(Int));}" ok)
    compare("struct Link(T:Type){let next:Link(T);} specialize Bad=Link(Int);" "Recursive value field")
    set(box "struct Box(T: Type) {let value:T;}")
    set(named "${box} specialize I=Box(Int);")
    # Anonymous applications infer arguments independently of the destination.
    compare("${box} func f()->Int{let x=Box(1);return x.value;}" ok "x: Box[(]Int[)]")
    compare("${box} func f(x:Box(Bool))->Bool{return x.value;}" ok)
    compare("${box} func f()->Box(Int){return Box(value:1);}" ok)
    compare("${box} func f()->Int{return Box(Box(1)).value.value;}" ok)
    compare("${box} struct Wrap(U:Type){let b:Box(U);} func f()->Int{return Wrap(Box(1)).b.value;}" ok)
    compare("struct Pair(A:Type,B:Type){let x:A;let y:B;} func f()->Bool{return Pair(y:true,x:1).y;}" ok)
    compare("${box} func f()->Int{let x:Box(Int64)=Box(1);return 0;}" "Initializer mismatch")
    compare("${box} func f()->Int{return Box().value;}" "Cannot infer type argument")
    compare("${box} func f()->Int{return Box(null).value;}" "Cannot infer type argument")
    compare("${box} func f()->Int{return Box(1,2).value;}" "Too many arguments")
    compare("${box} func f()->Int{return Box(bad:1).value;}" "Unknown field")
    compare("${box} func f()->Int{return Box(value:1,value:2).value;}" "Duplicate argument")
    compare("struct Both(T:Type){let a:T;let b:T;} func f()->Int{return Both(1,true).a;}" "Conflicting types")
    compare("${named} func f()->I{return Box(1);}" "Return type mismatch")
    compare("struct X(T:Type){let v:T;let v:T;} func f()->Int{return X(1,2).v;}" "Duplicate field")
    compare("struct X(T:Type){let v:T;let b:Missing;} func f()->Int{return X(1,2).v;}" "Unknown type")
    compare("struct X(T:Type){let v:T;let b:T;} func f()->Int{return X(v:1,2).v;}" "Positional argument after named argument")
    compare("struct X(T:Type){let v:T;let b:T;} func f()->Int{return X(1).v;}" "Missing argument")
    compare("${named} specialize J=Box(I); func f()->Int{return J(I(1)).value.value;}" ok)
    compare("${box} specialize A=Box(B); specialize B=Box(A);" "Recursive value field")
    compare("import std.strings; func f()->Int{return parseInt(\"1\").value;}" ok)
    compare("${named} specialize B=Box(Bool); func f()->Bool{let x=I(1);let y=B(true);return y.value;}" ok "y: B")
    compare("struct Pair(A:Type,B:Type){let x:A;let y:B;} specialize P=Pair(Int,Bool); func f()->Bool{return P(1,true).y;}" ok)
    compare("struct Buf(T:Type){let data:[T;2];} specialize BI=Buf(Int); func f(x:BI)->Int{return x.data[0];}" ok)
    compare("struct Ptr(T:Type){let p:*T;} specialize Node=Ptr(Node);" ok)
    compare("${named} func f()->Int{return I(true).value;}" "Argument type mismatch")
    compare("${named} func f()->I{return I();}" "Missing argument")
    compare("${named} func f()->I{return I(1,2);}" "Too many arguments")
    compare("${named} specialize J=Box(Int); func f()->I{return J(1);}" "Return type mismatch")
    compare("${box} specialize X=Box(X);" "Recursive value field")
    compare("${box} specialize X=Box(Bool,Int);" "Wrong type argument count")
    compare("${box} specialize X=Box(Void);" "Void field")
    compare("${box} specialize X=Box(Missing);" "Unknown type")
    compare("specialize X=Missing(Int);" "Unknown record template")
    compare("struct Bad(T:Type,T:Type){let value:T;}" "Duplicate type parameter")
    file(WRITE "${work}/lib/box.e" "${box}")
    compare("import lib; func f()->Int{return Box(42).value;}" ok)
    compare("import lib; specialize X=lib.Box(Int); func f()->Int{return X(2).value;}" ok)
    compare("import lib; specialize X=Box(Int); func f()->Int{return X(2).value;}" ok)
    compare("import lib; specialize X=other.Box(Int);" "Unknown record template")
    return()
endif()

if(ARCHIVE_ONLY)
    file(MAKE_DIRECTORY "${work}/publish")
    file(WRITE "${work}/publish/a.e" [=[
func twice(x: Int) -> Int {return x+x;}
@private func hidden()->Bool{return true;}
func select(flag: Bool, x: Int64) -> Int64 {if(flag){return x;} return Int64(0);}
func label()->String{return "ok";}
func wide(x: UInt64)->UInt64{return x;}
func fraction(x: Float32)->Float32{return x;}
]=])
    file(WRITE "${work}/publish/b.e" "import a; func four(x: Int)->Int{return twice(twice(x));}")
    execute_process(COMMAND "${ELITE}" --lib "${work}/publish" -o "${work}/tools.elp"
        COMMAND_ERROR_IS_FATAL ANY)
    compare("import tools; func f()->Int{return four(1);}" ok)
    compare("import tools; func f(x:Int64)->Int64{return select(true,x);}" ok)
    compare("import tools; func f()->String{return label();}" ok)
    compare("import tools; func f(x:UInt64)->UInt64{return wide(x);}" ok "wide: UInt64")
    compare("import tools; func f(x:Float32)->Float32{return fraction(x);}" ok "fraction: Float32")
    compare("import tools; func f()->Int{return twice(true);}" "Argument type mismatch")
    compare("import tools; func f()->Bool{return hidden();}" "Unknown function: hidden")
    file(APPEND "${work}/tools.elp" "trailing")
    execute_process(COMMAND "${DRIVER}" --types "${grammar}" "${path}"
        RESULT_VARIABLE status ERROR_VARIABLE error OUTPUT_VARIABLE types)
    if(NOT status STREQUAL "1" OR NOT types STREQUAL "" OR NOT error MATCHES "invalid or unsupported binary package")
        message(FATAL_ERROR "Expected atomic archive rejection: ${status} ${error} [${types}]")
    endif()
    return()
endif()

if(STANDARD_ONLY)
    # Embedded declarations should work without a stdlib source directory in cwd.
    compare("import std.math; func f()->Int {return min(1,2);}" ok)
    compare("import std.math; func f()->Int {return min(true,2);}" "No matching overload" "No matching overload")
    compare("import std.io; func f()->Bool{return println(\"ok\");}" ok)
    compare("import std.io; func f()->Int{return fclose(null);}" "Unknown function: fclose")
    compare("import std.strings; func f()->Bool{return startsWith(\"abc\",\"a\");}" ok)
    compare("import std; func f()->Int{return clamp(1,2,3);}" ok)
    return()
endif()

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


compare_type("${use} func f(flag: Bool, wide: Int64) -> Int64 {
    let joined: _; if(flag){joined=1;} else {joined=wide;} return joined;}" joined Int64 Int64)
compare_type("${use} func f(a: Int16, b: UInt16) -> Int {
    let promoted = a+b; return promoted;}" promoted Int Int32)
compare_type("${use} func id(T: Type, x: T) -> T {return x;}
    func f() -> Bool {let selected = id(true); return selected;}" selected Bool Bool)

compare("func f() -> Int {let xs = [1,2,3]; let first = xs[0]; return first;}" ok "first: Int\n")
compare("func f() -> Int {let xs: [Int; 2] = [1,2]; return len(xs);}" ok)
compare("func f() -> Int {let xs = [1,true]; return xs[0];}" "Array element type mismatch")

# Rectangular and nested arrays, heap allocation and constant extents.
compare("func f(i: Int) -> Int {let a: [Int;2,3] = [[1,2,3],[4,5,6]]; a[i,1] = 9; return a[4];}" ok)
compare("func f(a: [Int;2,2,2]) -> Int {return a[1,0,1];}" ok)
compare("func f() -> Int {let a = [[1,2],[3,4]]; a[1][0] = 9; return a[1,0];}" ok)
compare("func f(n: Int) -> [Int;] {return new Int[n];}" ok)
compare("func f(n: Int) -> Int {let a = new Int[n,3]; a[0,1] = 42; let x = a[1]; delete[] a; return x;}" ok)
compare("func f(n: Int) -> Void {let a = new Int[n][2]; a[0][1] = 1; delete[] a[0]; delete[] a;}" ok)
compare("func f() -> Int {const n = 2; let a: [Int;n*2-1] = [1,2,3]; return len(a);}" ok)
compare("func f() -> Int {const a = [1,2]; let b: [Int;len(a)+1] = [1,2,3]; return b[2];}" ok)
compare("func f() -> Int {let a: [Int;2,2] = [[1],[2,3]]; return 0;}" "Array length mismatch")
compare("func f(a: [Int;2,3]) -> Int {return a[0,3];}" "Array index out of bounds")
compare("func f(a: [Int;2,3]) -> Int {return a[6];}" "Array index out of bounds")
compare("func f(n: Int) -> Void {let a = new Int[n,2]; a[0,1,2] = 0;}" "rank mismatch")
compare("func f() -> Void {let a = new Int[-1];}" "Negative array length")
compare("func f() -> Void {let a = new Int[true];}" "integer array length")
compare("func f() -> Void {delete[] [1,2];}" "requires a heap array")
compare("func f(n: Int) -> Void {let a: [Int;n];}" "cannot access runtime storage" "non-negative fixed array length")
compare("func f() -> Int {let a = [1,2]; let b: [Int;len(a)]; return 0;}" "cannot access runtime storage" "non-negative fixed array length")
compare("func f() -> Void {let a: [Int;1-2];}" "non-negative fixed array length")
compare("func f(a: [Int;]) -> Int {return a[false];}" "integer index")
compare("func f() -> Int {let a: [Int;2*3] = [1,2,3,4,5,6]; return a[5];}" ok)
compare("func f() -> Int {let a: [Int;2,2]; a[1,0] = 42; return a[2];}" ok)
compare("func f() -> Int {let a: [Int;2,2]; a[1,0] = 42; return a[1];}" "possibly uninitialized")
compare("func f(i:Int) -> Int {let a: [Int;2,2]; a[i,0] = 42; return a[i,0];}" "possibly uninitialized")
compare("func f(i:Int) -> Int {let a: [Int;2]; if (i>0) {a[0]=1;} return a[0];}" "possibly uninitialized")
compare("func f() -> Int {let a: [Int;2]; a[0] = a[0]+1; return a[0];}" "possibly uninitialized")
compare("func f() -> Void {let a: [Int;1+1,2];}" ok)
compare("func f() -> Void {let a: [Int;1-2,2];}" "non-negative fixed array length")
compare("const N = 2; func f(a: [Int;N]) -> [Int;N] {return a;}" ok)


# Check real bootstrap code using the new semantic pass, not only fixtures.
set(self "${root}/compiler/typesystem/types/Types.e")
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

# Reads and writes use the same index rules. Parameters are immutable.
set(array "let a: [Int; 2] = [1,2];")
compare("func f(i: UInt64) -> Void { ${array} a[i]=2; a[0]+=1; }" ok)
compare("func f() -> Void { ${array} a[0]=true; }" "Invalid assignment")
compare("func f(p: [Int; 2]) -> Void { p[0]=2; }" "Invalid assignment")
compare("func f() -> Void { let s: String=\"a\"; s[0]=2; }" "Invalid assignment")
compare("func f() -> Void { ${array} a[true]=2; }" "Expected integer index")
compare("func f() -> Void { ${array} a[-1]=2; }" "Array index out of bounds")
compare("func f() -> Int { ${array} return a[2]; }" "Array index out of bounds")
compare("func f() -> UInt8 { return \"é\"[1]; }" ok)
compare("func f() -> UInt8 { return \"é\"[2]; }" "String index out of bounds")
compare("func f(s: String) -> UInt8 { return s[-1]; }" "String index out of bounds")

compare("func f() -> Int { let x = 1; defer x += 2; return x; }" ok)
compare("func f() -> Int { defer 1; return 0; }" "defer requires a Void action")
compare("func f() -> Int { defer return 1; return 0; }" "defer requires an expression statement")
compare("func f() -> Int { let x = 0; let g: Fn(Int, Int) = (n: Int) => x += n; return g(1); }" "Invalid assignment")
compare("func f() -> Int { let x: Int; defer x = 2; return x; }" "possibly uninitialized")

# Metadata parameters are values. Bare Type parameters in ordinary
# generic functions still participate in specialization.
set(row "struct Row { let id: Int; let flag: Bool; }")
compare("${row} func first(T: Type) -> Type { let fs = fields(T); return fs[0].type; }
    func f() -> String { return typeName(first(Row)); }" ok "fs: Fields")
compare("func f() -> String { return typeName(fields()); }" "Expected a compile-time Type" "Expected Type for typeName")
compare("${row} func f() -> Int { let fs = fields(Row); let item = fs[1]; return fs.length + item.offset; }" ok "item: Field")
compare("${row} func f() -> Bool { let item = fields(Row)[0]; return item.writable && item.name == \"id\" && sameType(item.type, Int); }" ok)
compare("${row} func f(r: Row) -> Int { return sizeOf(typeOf(r)) + alignOf(Row) + fieldCount(Row); }" ok)
compare("func build(T: Type) -> Type { let fs = fields(); fs = fs.append(\"id\", T); return recordOf(fs); }
    func f() -> Int { return fieldCount(build(Int)); }" ok)
compare("func build(T: Type) -> Type { return recordOf(\"items\", arrayOf(T, 3)); }
    func f() -> Bool { return isArray(fields(build(Int))[0].type); }" ok)
compare("${row} struct Info { let identity: Type; let members: Fields; }
    func describe(T: Type) -> Info { return Info(T, fields(T)); }
    func at(info: Info, i: Int) -> Field { return info.members[i]; }
    func f() -> Int { return bitWidth(at(describe(Row), 0).type); }" ok)
compare("func f() -> Int { return fields(Int).length; }" "fields expects a struct type")
compare("${row} func f() -> Int { return fields(Row)[2].offset; }" "Field index out of bounds")
compare("${row} func f() -> Int { return fields(Row)[0].bad; }" "Unknown field property")
compare("${row} func f() -> Int { return fields(Row)[true].offset; }" "Expected non-negative" "Expected integer index")
compare("func f() -> Int { return fields().append(\"x\", 1).length; }" "Expected a compile-time Type" "Expected Type")

# Rejections that require evaluating a concrete call, not just its signature.
compare("func f(n:Int)->Int { let T = arrayOf(Int, n); return 0; }" "cannot access runtime storage")
compare("func f()->Int { let T = arrayOf(Int, -1); return 0; }" "non-negative fixed array length" "Invalid array length")
compare("func f()->Int { let T = recordOf(fields()); return 0; }" "nonempty Fields")
compare("func f()->Int { let T = recordOf(\"a\", Int, \"a\", Bool); return 0; }" "Duplicate field")
compare("func f()->Int { let T = recordOf(\"a-b\", Int); return 0; }" "valid field name")
compare("func f()->Int { let n = fields().append(\"n\", Int)[0].offset; return n; }" "Field offset requires a record layout")
compare("enum E: UInt64 { Max = 18446744073709551615, Zero = 0 } func f()->E{return E.Max;}" ok)
compare("enum E { A, A }" "Duplicate enum variant")
compare("enum E { A = 3, B, C = 4 }" "Duplicate enum value")
compare("enum E: Float { A }" "integer")
compare("enum E: UInt8 { A = 255, B }" "out of range")
compare("enum E: UInt8 { A = -1 }" "out of range")
compare("enum E: Int8 { A = 128 }" "out of range")
compare("enum E { A } struct E {}" "Duplicate type")
compare("enum E { A } func f()->Int{return E.A;}" "Return type mismatch")
compare("enum E { A } func f()->E{return E.B;}" "Unknown enum variant")
compare("enum E { A, B } func f(x:E)->Int{return match x {E.A => 0};}" "Non-exhaustive match")
compare("union U { a:Int; a:Float; }" "Duplicate field")
compare("union U { x:U; }" "Recursive value")
compare("union U { x:Fn(Int, Int); }" "trivial")
compare("union U { next:*U; x:Int; }" ok)
compare("union U { x:Int; y:Float; } func f()->Int{return U(x:42).x;}" ok)
compare("enum E { A = 1 + 1 }" "Expected integer literal")
compare("enum E { A, B } func f(x:E)->Int{return match x {E.A=>0,E.A=>1,_=>2};}" "Duplicate match pattern")
compare("union U { a:String; b:Int; }" ok)
compare("union U { a:Int; b:Int; } func f()->U{return U(1);}" "Union requires exactly one named field")

# Array slices are views with independent bounds and inherited writability.
file(READ "${root}/examples/basics/slices.e" sample)
compare("${sample}" ok)
compare("func f()->Int{let a=[1,2];let v=a[:];let w=v[1:];w[0]=3;return w[0];}" ok)
compare("func f(a:[Int;2])->Int{let v=a[:];let w=v[1:];w[0]=3;return w[0];}" "Invalid assignment")
compare("func f()->Int{let a=[1,2];return len(a[2:1]);}" "Reversed slice bounds")
compare("func f()->Int{let a=[1,2];return len(a[:3]);}" "Slice bound out of range")
compare("func f()->Int{let a=[1,2];return len(a[-1:]);}" "Negative slice bound")
compare("func f()->Int{let a=[1,2];return len(a[true:]);}" "Expected integer slice bound")
compare("func f()->Int{return len([1,2][:]);}" "Cannot borrow a temporary array")
