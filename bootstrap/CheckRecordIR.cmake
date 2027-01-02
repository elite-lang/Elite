cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap typed records")
file(MAKE_DIRECTORY "${work}/app" "${work}/lib")
set(path "${work}/app/main.e")

function(check source status)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${DRIVER}" --typed-ir "${root}/src/Parser/Elite.sdf3" "${path}"
        RESULT_VARIABLE result OUTPUT_VARIABLE output ERROR_VARIABLE error)
    if(NOT result STREQUAL status OR (status AND NOT output STREQUAL "") OR (NOT status AND NOT error STREQUAL ""))
        message(FATAL_ERROR "${source} returned ${result}\n${output}\n${error}")
    endif()
    foreach(pattern IN LISTS ARGN)
        if(NOT "${output}${error}" MATCHES "${pattern}")
            message(FATAL_ERROR "Missing ${pattern}\n${output}\n${error}")
        endif()
    endforeach()
endfunction()

file(READ "${root}/examples/bootstrap/records/main.e" example)
check("${example}" 0
    "t1 = record Box @[0-9]+ [{]active:t3, point:t2[}]"
    "t2 = record Point @[0-9]+ [{]x:t4, y:t4[}]"
    "t4 = scalar Int" "%4:t2 = construct @[0-9]+ %2 %3"
    "%5:t1 = construct @[0-9]+ %1 %4" "field p[0-9]+ #1 @" "%7:t2 = load p"
    "%8:t4 = call @[0-9]+ %7" "sum[(]p:t2[)] -> t4" "%12:t4 = [+] %10 %11")
check("struct Node { let next: *Node; let data: [Int; 12]; let view: *const Node; }" 0
    "ptr [*]Node element=t1" "array .*element=t3 count=12" "constptr [*]const Node element=t1")
check("struct A { let b: B; } struct B { let a: A; }" 1 "Recursive value field")
check("struct Loop { let children: [Loop; 2]; }" 1 "Recursive value field")
check("struct X { let n: Int; } func f() -> Int { return X(true).n; }" 1 "Argument type mismatch")
check("func ok() -> Int { return 42; } func bad() -> Int { return 6 / 2; }"
    0 " = / %")
check("struct Pair { let items: [Int; 2]; }
    func f() -> Int { let p = Pair([20,22]); let q = &p; return (*q).items[1]; }"
    0 "array %" "addressOf p" "deref %" "load p" "field p" "index p")
check("struct Box { let n: Int; }
    func f(x: Box) -> Int { return x.n; }
    func f(x: Bool) -> Int { return 1; }
    func test() -> Int { return f(Box(42)); }" 0 "call @" "literal 42")
check("struct Pair { let a: Int; let b: Int; }
    func bad() -> Pair { return Pair(1); }" 1 "Missing argument")
file(WRITE "${work}/lib/types.e" "struct X { let n: Int; } func wrap(n: Int) -> X { return X(n); }")
check("import lib; func main() -> Int { return wrap(42).n; }" 0 "record X" "call @" "temporary %" "field p")

# Identical names in disjoint scopes must not share nominal types.
file(MAKE_DIRECTORY "${work}/other" "${work}/inference")
file(WRITE "${work}/other/types.e" "struct Hidden { let n: Bool; } func one() -> Bool { return Hidden(true).n; }")
file(WRITE "${work}/lib/types.e" "import other; func two() -> Bool { return one(); }")
check("import lib; struct Hidden { let n: Int; } func main() -> Int { return Hidden(42).n; }"
    0 "t1 = record Hidden @[0-9]+ [{]n:t3[}]" "t2 = record Hidden @[0-9]+ [{]n:t4[}]"
    ":t1 = construct" ":t2 = construct")
# The SSA path must use the same scope-sensitive record identities.
execute_process(COMMAND "${DRIVER}" --ssa "${root}/src/Parser/Elite.sdf3" "${path}"
    RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
if(NOT status STREQUAL "0" OR NOT ir MATCHES "Bool = bool 1" OR NOT ir MATCHES "Int = int 42")
    message(FATAL_ERROR "Record layout crossed module boundaries: ${error} ${ir}")
endif()
configure_file("${root}/library/inference/rules.e" "${work}/inference/rules.e" COPYONLY)
check("import inference; struct Wide { let n: Int64; } func wrap(x: Int) -> Wide { return Wide(x); }"
    0 "t2 = scalar Int64" "%2:t2 = convert %1" "%3:t1 = construct @[0-9]+ %2")

check("struct P { let n: Int; } func f() -> Int {
    let p = P(0); while (p.n < 42) { p.n += 1; } return p.n; }"
    0 "WhileStmt" "field p" "store p" "discard")
check("struct P { let n: Int; } func bad(p: P) -> Int { p.n = 1; return p.n; }"
    1 "Field assignment requires a mutable local")
check("struct P { let n: Int; } func bad() -> Int { let p = P(0); p.n = true; return p.n; }"
    1 "Field assignment type mismatch")
check("struct P { let n: Int; } func bad() -> Int { let p: P; p.n = 1; return p.n; }"
    1 "possibly uninitialized")

# A plain store takes a place directly. Address formation never loads x.
check("func f() -> Int { let x = 0; x = 42; let p = &x; return *p; }"
    0 "p1:t1 = local @[0-9]+ rw" "%3:t1 = literal 42" "%4:t1 = store p1 %3"
    "t3 = ptr [*]Int element=t1" "%6:t3 = addressOf p1" "deref %8 rw" "%9:t1 = load p3")
check("func f(p: *Int) -> Int { *p = 42; return *p; }"
    0 "parameter @[0-9]+ ro" "deref %1 rw" "store p2")
check("func f(p: *const Int) -> Int { *p = 1; return *p; }" 1 "Invalid assignment")
check("struct P { let x: Int; } func f(p: *const P) -> Int { (*p).x = 2; return 0; }"
    1 "Field assignment requires a mutable local")
check("func f(a: [Int; 2]) -> Int { a[1] = 2; return 0; }" 1 "Invalid assignment")
check("func f() -> Int { let q = &(1 + 2); return *q; }" 1 "Invalid operand for")
check("func f() -> Int { let a = [1, 2]; let i = 0; a[i++] += 3; return i; }"
    0 "index p1 %[0-9]+ rw" "postStore p2" "load p3" "store p3")
check("struct P { let x: Int; } func field(p: *P) -> *Int { return &p.x; }"
    0 "deref %1 rw" "field p2 #0" "addressOf p3")
check("struct Box(T:Type) { let x:T; } specialize I=Box(Int);
    func make() -> I { return I(42); }" 0 "record I" "construct @" "literal 42")
check("struct Text { let s:String; } func make() -> Text { return Text(\"abc\"); }"
    0 "scalar String" "string #0" "construct @")

check("func add(x: Int) -> Fn(Int, Int) { return (n: Int) => x + n; }
    func main() -> Int { let f = add(2); return f(40); }"
    0 "function Fn" "closure @[0-9]+ %[0-9]+" "indirect %[0-9]+ %[0-9]+")
check("func f(x: Int) -> Int { let n = x; defer n += 1; return n; }"
    0 "store p2" "defer %" "return @")
check("func f(x: Int64) -> Bool { return x < 42; }"
    0 "convert %" "< %[0-9]+ %[0-9]+")

# Applications of the same template have distinct field layouts. Parameter
# names affect routing but never reorder evaluation of caller expressions.
check("struct Box(T:Type) { let value:T; }
    func read(x:Box(Box(Int))) -> Int { return x.value.value; }
    func main()->Int { return read(Box(Box(42))); }"
    0 "record Box[(]Box[(]Int[)][)]" "construct @" "field p")
check("func add(a:Int=40,b:Int=1)->Int{return a+b;}
    func main()->Int{return add(b:2);}" 0 "literal 40" "literal 2" "call @")
check("func bad(a:Int,b:Int=a)->Int{return a+b;}" 1 "Expected literal default: b")
check("struct P { let x:Int; let y:Int=2; }
    func main()->Int { let p=new P(x:40); defer delete p; return p.x+p.y; }"
    0 "literal 40" "literal 2" "construct @")
check("struct P { let x:Int; let y:Int=2; }
    func main()->Int { return P(x:40,x:2).x; }" 1 "Duplicate argument: x")
check("struct P { let x:Int; let y:Int=2; }
    func main()->Int { return P(y:2).x; }" 1 "Missing argument: x")
check("struct P { let x:Int; } operator -(p:P)->P{return P(-p.x);}
    func main()->Int{let q=-P(2);return q.x+44;}" 0 "call @" "unary-")

# A compile-time match evaluates only the selected arm and materializes
# its result in the caller. The other arm would divide by zero.
check("enum Code { Fail, Ready }
    func score(x:Code)->Int{return match x { Code.Fail => 1/0, Code.Ready => 40+2 };}
    func main()->Int{return eval(score(Code.Ready));}" 0 "literal 42")
check("enum Code { Fail, Ready }
    func choose(b:Bool)->Code {match b { true => {return Code.Ready;}, false => {return Code.Fail;} }}"
    0 "literal 1" "match")

# The address and indexed paths must observe the same storage, including
# when a call mutates the indexed cell after the old value has been read.
function(run_record_case source)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${DRIVER}" --run "${path}" RESULT_VARIABLE result
        OUTPUT_VARIABLE output ERROR_VARIABLE error)
    if(NOT result STREQUAL "42" OR NOT output STREQUAL "" OR NOT error STREQUAL "")
        message(FATAL_ERROR "${source} returned ${result}\n${output}\n${error}")
    endif()
endfunction()
# Reversed named arguments must evaluate b first, then a, exactly once.
run_record_case([=[
func take(a: Int, b: Int) -> Int { return a * 10 + b; }
func main() -> Int {
    let i = 2;
    return take(b: i++, a: i++) + i + 6;
}
]=])

run_record_case([=[
func change(p:*Int)->Int{*p=80; return 2;}
func main()->Int{
    let a=[40,0]; let i=0;
    a[i++] += change(&a[0]);
    if(i!=1){return 1;}
    return a[0];
}
]=])
run_record_case([=[
func main()->Int{
    let a=new Int[2,3]; defer delete[] a;
    let p=&a[0,0]; let q=p+5;
    q[-1]=40; p[2]=2;
    let d:Int64=p-q;
    if(d != -5 || q != &a[1,2]){return 1;}
    return a[1,1]+a[0,2];
}
]=])
run_record_case([=[
func main()->Int{
    let a=new Float[2,3]; defer delete[] a;
    a[1,2]=40.5;
    let n=a[5]; let old=n++;
    if(old!=40.5 || n!=41.5){return 1;}
    return Int(n+0.5);
}
]=])
run_record_case("func main()->Int { let n:Int64=4294967338; return Int(n); }")
check("func fail(p:*const Int)->Int{p[0]=1;return p[0];}" 1 "Invalid assignment")

run_record_case([=[
func main() -> Int {
    let x = 40;
    let y = 42;
    let p = &x;
    let pp = &p;
    if (**pp != 40) { return 1; }
    p = &y;
    return **pp;
}
]=])
