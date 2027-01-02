cmake_minimum_required(VERSION 3.20)
set(suite "bootstrap captures")
include("${CMAKE_CURRENT_LIST_DIR}/SourceSSAChecks.cmake")

# The address is captured by value. Its pointee can change between
# creating and invoking the closure, even across a helper call.
compare([=[
func main() -> Int {
    let x = 38;
    let p = &x;
    let f: Fn(Int,Int) = (n:Int) => *p + n;
    x = 39;
    return f(3);
}
]=] 42 "Closure")
compare([=[
func make(p: *Int) -> Fn(Int,Int) { return (n:Int) => *p + n; }
func main() -> Int {
    let x = 39;
    let f = make(&x);
    x = 40;
    return f(2);
}
]=] 42 "Closure")

# An array capture shares storage, including when the lambda is returned.
compare([=[
func make(a: [Int;]) -> Fn(Int,Int) { return (n:Int) => a[0] + n; }
func main() -> Int {
    let a = new Int[2];
    defer delete[] a;
    a[0] = 39;
    let f = make(a);
    a[0] = 40;
    return f(2);
}
]=] 42 "Closure" "ArrayFree")

# The owner drops its reference on exit. Exercise the bootstrap allocation
# protocol without reading a released buffer in a different runtime.
file(WRITE "${path}" [=[
func make() -> Fn(Int, Int) {
    let a = new Int[2];
    defer delete[] a;
    a[0] = 39;
    return (n:Int) => a[0] + n;
}
func main() -> Int { return make()(3); }
]=])
check_llvm("${path}" 42)
execute_process(COMMAND "${runner}" "${grammar}" "${path}" RESULT_VARIABLE actual)
if(NOT actual STREQUAL "42")
    message(FATAL_ERROR "SSA array capture returned ${actual}")
endif()

function(reject_escape source)
    file(WRITE "${path}" "${source}\nfunc main()->Int { return make()(3); }")
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT ir STREQUAL "" OR NOT error MATCHES "Pointer results may escape local storage")
        message(FATAL_ERROR "Expected escaping stack capture to fail, got ${status} ${error} ${ir}")
    endif()
endfunction()
reject_escape("func make()->Fn(Int,Int){let x=39;let p=&x;return (n:Int)=>*p+n;}")
reject_escape("func borrow(p:*Int)->Fn(Int,Int){return (n:Int)=>*p+n;}
    func make()->Fn(Int,Int){let x=39;return borrow(&x);}")
reject_escape("func make()->Fn(Int,Int){let x=39;let p=&x;let f:Fn(Int,Int)=(n:Int)=>*p+n;return (n:Int)=>f(n);}")

# Both phi inputs must be retained before either source is dropped.
compare([=[
func lift(n: Int) -> Fn(Int, Int) { return (x: Int) => n + x; }
func main() -> Int {
    let f = lift(1);
    let g = lift(2);
    let i = 0;
    while (i < 11) {
        let t = f;
        f = g;
        g = t;
        i++;
    }
    return f(0) * 20 + g(1);
}
]=] 42 "Fn.*phi" "IndirectCall")
compare([=[
struct Pair { let x:Int; let y:Int; }
func make(p:Pair) -> Fn(Int,Int) { return (n:Int)=>p.x+p.y+n; }
func main()->Int{let f=make(Pair(1,2)); return f(39);}
]=] 42 "Closure" "IndirectCall")
compare([=[
func main()->Int{let a=[1,2]; let f:Fn(Int,Int)=(n:Int)=>a[0]+a[1]+n;return f(39);}
]=] 42 "Closure" "IndirectCall")

# Replacing one live closure requires at most the old and new snapshots.
# An allocation counter catches unbounded retention even if exit frees all.
file(WRITE "${path}" [=[
func lift(b: Bool, n: Int) -> Fn(Int, Int) {
    return (x: Int) => if (b) { n + x } else { n - x };
}
func main() -> Int {
    let c = lift(true, 2);
    let n = 0;
    while (n < 100000) {
        c = lift(true, n);
        n++;
    }
    return c(-99957);
}
]=])
check_llvm("${path}" 42)
if(CC AND CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux")
    execute_process(COMMAND "${CXX}" "${work}/program.o" "${root}/test/bootstrap/CheckClosureAllocations.cpp"
        -Wl,--wrap=main,--wrap=calloc,--wrap=free -o "${work}/closure-count" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${work}/closure-count" RESULT_VARIABLE result TIMEOUT 5)
    if(NOT result STREQUAL "42")
        message(FATAL_ERROR "Closure replacement failed: ${result}")
    endif()
endif()
