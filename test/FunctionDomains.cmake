set(root "${CMAKE_CURRENT_BINARY_DIR}/function-domains")
file(MAKE_DIRECTORY "${root}/app" "${root}/left" "${root}/right")
file(WRITE "${root}/.elite-root" "")
set(file "${root}/app/main.e")

function(probe name expected program)
    file(WRITE "${file}" "${program}")
    execute_process(COMMAND "${ELITE}" --emit-ir "${file}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(expected STREQUAL "ok")
        if(NOT status EQUAL 0)
            message(FATAL_ERROR "${name} failed: ${error}")
        endif()
        set(result "${ir}" PARENT_SCOPE)
    elseif(NOT status EQUAL 1 OR NOT error MATCHES "${expected}")
        message(FATAL_ERROR "${name} expected ${expected}, got ${status}: ${error}")
    endif()
endfunction()

# Require equality at compile time, including in builds without JIT.
set(assertion [=[
@comptime func subset(F: Function, S: Function) -> Function where F in S { return F; }
]=])
set(base [=[
func read(x: Int) -> Int { return x; }
func clear(x: *Int) -> Void { *x = 0; }
func main() -> Int { return read(42); }
]=])
probe(baseline ok "${base}")
set(before "${result}")
set(algebra [=[
let Read = read;
let Write: Function = clear;
let All = Read | Write;
@comptime func remaining(S: Function, remove: Function) -> Function {
    let result: Function = S;
    result = result & ~remove;
    return result;
}
let Only = remaining(All, Write);
let A = subset(Read, Only);
let B = subset(Only, Read);
let C = subset(All - Only, Write);
let D = subset(~Read & ~Write, ~All);
let E = subset(~All, ~Read & ~Write);
let Empty = subset(All & ~All, Read - Read);
]=])
probe(algebra ok "${base}${assertion}${algebra}")
if(NOT before MATCHES "FunctionDecl" OR NOT result STREQUAL before)
    message(FATAL_ERROR "Compile-time function sets changed runtime IR: ${before} vs ${result}")
endif()
probe(rejected "unsatisfied function constraint" "${base}${assertion} let bad = subset(clear, read);")
probe(notCallable "Function set is not callable" "${base}
let Both = read | clear;
func invalid() -> Int { return Both(1); }")

foreach(package left right)
    file(WRITE "${root}/${package}/api.e" "func same(x: Int) -> Int { return x; }")
endforeach()
set(packages "import left; import right; ${assertion}
let Left = left.same;
let Right = right.same;
let Both = Left | Right;")
probe(qualified ok "${packages} let ok = subset(Both - Right, Left);")
probe(packageIdentity "unsatisfied function constraint" "${packages} let bad = subset(Left, Right);")
set(overloads "${assertion}
func choose(x: Int) -> Int { return x; }
func choose(x: Bool) -> Bool { return x; }
let I = functionsOf(choose, Fn(Int, Int));
let B = functionsOf(choose, Fn(Bool, Bool));")
probe(overloads ok "${overloads} let all = subset(choose, I | B); let both = subset(I | B, choose);")
probe(overloadIdentity "unsatisfied function constraint" "${overloads} let bad = subset(I, B);")
set(erased "${assertion}
func identity(T: Type, x: T) -> T { return x; }
let Integers = identity(Int);
let Floats = identity(Float);")
probe(erased ok "${erased} let ok = subset(identity(Int), ~Floats & Integers);")
probe(erasedIdentity "unsatisfied function constraint" "${erased} let bad = subset(Integers, Floats);")
probe(boundCallback ok "${erased}
func apply(F: Fn(Int, Int)) -> Int where F in Integers { return F(42); }
func main() -> Int { return apply(identity(Int)); }")
probe(wrongBoundCallback "callback membership" "${erased}
func apply(F: Fn(Int, Int)) -> Int where F in Floats { return F(42); }
func main() -> Int { return apply(identity(Int)); }")
set(generic "${assertion}
func keep(x: T) -> T where T in Any { return x; }
let K = keep(Int);")
probe(monomorphic ok "${generic} let ok = subset(keep(Int), K);")
probe(instanceIdentity "unsatisfied function constraint" "${generic} let bad = subset(keep(Float), K);")
probe(recordShadow ok "struct Function { let x: Int; }
func push(x: Function) -> Function { return x; }
func main() -> Int { return push(Function(42)).x; }")
probe(unusedGeneric ok "${generic} let X = functionsOf(keep, Fn(Int, Int)); let Same = subset(K, X);")
if(result MATCHES "FunctionDecl")
    message(FATAL_ERROR "Unused function-set specialization emitted a runtime function: ${result}")
endif()
probe(usedGeneric ok "${generic}
func apply(F: Fn(Int, Int)) -> Int where F in K { return F(42); }
func main() -> Int { return apply(keep); }")
string(REGEX MATCHALL "FunctionDecl" emitted "${result}")
list(LENGTH emitted count)
if(NOT count EQUAL 3)
    message(FATAL_ERROR "Expected exactly one specialization, apply and main: ${result}")
endif()
file(WRITE "${root}/left/api.e" [=[
func same(x: Int) -> Int { return x; }
@comptime func remove(S: Function, X: Function) -> Function { return S - X; }
]=])
probe(importedGenerator ok "${packages}
let FromLeft = left.remove(Both, Right) & Both;
let A = subset(Left, FromLeft);
let B = subset(FromLeft, Left);")
